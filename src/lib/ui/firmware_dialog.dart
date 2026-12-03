import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/models/enums.dart';
import '../domain/models/firmware_image.dart';
import '../domain/models/firmware_package.dart';
import '../l10n/app_localizations.dart';
import '../protocol/firmware_transfer.dart';
import '../services/transfer_eta.dart';
import '../state/session.dart';

final firmwareFilePickerProvider = Provider<Future<XFile?> Function()>(
  (ref) =>
      () => openFile(
        acceptedTypeGroups: const [
          XTypeGroup(
            label: 'Firmware image or package',
            extensions: ['be', 'BE', 'zip', 'ZIP'],
          ),
        ],
      ),
);

final firmwareSaveLocationProvider =
    Provider<Future<FileSaveLocation?> Function(String suggestedName)>(
      (ref) =>
          (suggestedName) => getSaveLocation(suggestedName: suggestedName),
    );

String _localizedModelLabel(
  FirmwareCandidate candidate,
  AppLocalizations l10n,
) => candidate.image.target == SessionMode.embroideryModule
    ? l10n.dialogsEmbroideryModule
    : candidate.models.isEmpty
    ? l10n.dialogsModelNotSpecified
    : candidate.modelLabel;

String _localizedCandidateLabel(
  FirmwareCandidate candidate,
  AppLocalizations l10n,
) =>
    '${_localizedModelLabel(candidate, l10n)} - ${candidate.image.version}'
    '${candidate.language == null ? "" : " - ${candidate.language}"} (${candidate.filename})';

Future<void> showFirmwareDialog(BuildContext context) => showDialog<void>(
  context: context,
  barrierDismissible: false,
  builder: (_) => const FirmwareDialog(),
);

class FirmwareDialog extends ConsumerStatefulWidget {
  const FirmwareDialog({super.key});

  @override
  ConsumerState<FirmwareDialog> createState() => _FirmwareDialogState();
}

class _FirmwareDialogState extends ConsumerState<FirmwareDialog> {
  SessionMode _target = SessionMode.sewingMachine;
  FirmwareOperation _operation = FirmwareOperation.verify;
  FirmwareImage? _image;
  List<FirmwareCandidate>? _candidates;
  FirmwareCandidate? _selectedCandidate;
  String? _filename;
  bool _running = false;
  bool _choosing = false;
  bool _cancelling = false;
  int _done = 0;
  int _total = 0;
  String? _detail;
  String? _error;
  String? _result;
  DateTime? _startedAt;
  DateTime? _lastUpdate;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _chooseFile() async {
    final l10n = AppLocalizations.of(context);
    setState(() => _choosing = true);
    try {
      final file = await ref.read(firmwareFilePickerProvider)();
      if (file == null) return;
      final bytes = await file.readAsBytes();
      final isZip = file.name.toLowerCase().endsWith('.zip');
      final candidates = isZip
          ? await compute(FirmwarePackage.decode, bytes)
          : null;
      final image = isZip ? null : FirmwareImage.decode(bytes);
      if (!mounted) return;
      setState(() {
        _filename = file.name;
        _image = image;
        _candidates = candidates;
        _selectedCandidate = null;
        _error = null;
        _result = null;
        _total = 0;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _filename = null;
          _image = null;
          _candidates = null;
          _selectedCandidate = null;
          _result = null;
          _total = 0;
          _error = l10n.dialogsFirmwareLoadFailed(error.toString());
        });
      }
    } finally {
      if (mounted) setState(() => _choosing = false);
    }
  }

  Future<void> _run() async {
    final l10n = AppLocalizations.of(context);
    final download = _operation == FirmwareOperation.download;
    final image = _image;
    final candidates = _operation == FirmwareOperation.verify
        ? _candidates
              ?.where((candidate) => candidate.image.target == _target)
              .toList()
        : null;
    if (!download &&
        (candidates != null
            ? candidates.isEmpty
            : image == null || image.target != _target)) {
      return;
    }
    FileSaveLocation? location;
    if (download) {
      setState(() => _choosing = true);
      try {
        final session = ref.read(machineSessionProvider);
        final info = _target == SessionMode.sewingMachine
            ? session.sewing
            : session.module;
        final version = (info?.version ?? 'unknown').replaceAll(
          RegExp(r'[^A-Za-z0-9._-]+'),
          '_',
        );
        final timestamp = DateTime.now().toIso8601String().replaceAll(':', '-');
        location = await ref.read(firmwareSaveLocationProvider)(
          'firmware-${_target == SessionMode.sewingMachine ? "sewing" : "embroidery"}-'
          '$version-snapshot-$timestamp.BE',
        );
        if (location == null || !mounted) return;
      } catch (error) {
        if (mounted) {
          setState(
            () => _error = l10n.dialogsOutputFileFailed(error.toString()),
          );
        }
        return;
      } finally {
        if (mounted) setState(() => _choosing = false);
      }
    }
    if (_operation == FirmwareOperation.upload) {
      final uploadImage = image!;
      final confirmed = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (context) => AlertDialog(
          title: Text(l10n.dialogsUploadFirmwareTitle),
          content: Text(
            '${l10n.dialogsUploadFirmwareConfirm(_selectedCandidate == null ? "$_filename (${uploadImage.version}${uploadImage.language == null ? "" : ", ${uploadImage.language}"})" : _localizedCandidateLabel(_selectedCandidate!, l10n), _target == SessionMode.sewingMachine ? l10n.dialogsSewingMachine : l10n.dialogsEmbroideryModule)}\n\n'
            '${uploadImage.isSnapshot ? "${l10n.dialogsSnapshotUploadWarning}\n\n" : ""}'
            '${l10n.dialogsFirmwarePowerWarning}',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(l10n.dialogsCancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(l10n.dialogsUpload),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    setState(() {
      _running = true;
      _cancelling = false;
      _error = null;
      _result = null;
      _done = 0;
      _total = 0;
      _detail = l10n.dialogsSelectingTarget;
      _startedAt = null;
      _lastUpdate = null;
    });
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && _running) setState(() {});
    });
    try {
      final result = await ref
          .read(machineSessionProvider.notifier)
          .runFirmware(
            image: image,
            candidates: candidates,
            target: _target,
            operation: _operation,
            progress: (done, total, detail) {
              _done = done;
              _total = total;
              if (!mounted) return;
              _detail = detail;
              final now = DateTime.now();
              _startedAt ??= now;
              if (mounted &&
                  (_lastUpdate == null ||
                      now.difference(_lastUpdate!) >=
                          const Duration(milliseconds: 250))) {
                _lastUpdate = now;
                setState(() {});
              }
            },
          );
      if (!mounted) return;
      String? saved;
      if (result.success && download) {
        final data = result.binaryData;
        if (data == null || data.isEmpty || location == null) {
          throw StateError(l10n.dialogsIncompleteFirmwareDownload);
        }
        _detail = l10n.dialogsSavingSnapshot;
        setState(() {});
        await XFile.fromData(data).saveTo(location.path);
        if (!mounted) return;
        saved = l10n.dialogsSavedSnapshot(data.length, location.path);
      }
      setState(() {
        _error = result.errorMessage == null
            ? null
            : l10n.dialogsFirmwareError(result.errorMessage!);
        _result = result.success ? saved ?? result.response : null;
      });
    } catch (error) {
      if (mounted) {
        setState(() => _error = l10n.dialogsFirmwareError(error.toString()));
      }
    } finally {
      _timer?.cancel();
      if (mounted) {
        setState(() {
          _running = false;
          _cancelling = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final session = ref.watch(machineSessionProvider);
    final enabled = !_running && !_choosing;
    final download = _operation == FirmwareOperation.download;
    final image = _image;
    final candidates = _candidates
        ?.where((candidate) => candidate.image.target == _target)
        .toList();
    final matching =
        _operation == FirmwareOperation.verify && candidates != null;
    final matches =
        download ||
        (matching
            ? candidates.isNotEmpty
            : image == null || image.target == _target);
    final uploadAvailable = session.isConnected;
    final canRun =
        enabled &&
        session.isConnected &&
        !session.busy &&
        (download || (matching ? candidates.isNotEmpty : image != null)) &&
        matches &&
        (_operation != FirmwareOperation.upload || uploadAvailable);
    final progress = _total == 0 ? null : _done / _total;
    final eta = _running
        ? transferEtaText(
            startedAt: _startedAt,
            done: _done,
            total: _total,
            localizations: l10n,
          )
        : null;
    final bankRanges = _target == SessionMode.sewingMachine
        ? l10n.dialogsSewingBankRanges
        : l10n.dialogsModuleBankRanges;
    // Only a transfer in progress holds the dialog shut. A file picker that
    // never appears must not be able to take the dialog with it.
    return PopScope(
      canPop: !_running,
      child: AlertDialog(
        title: Text(l10n.dialogsFirmware),
        content: SizedBox(
          width: 560,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(l10n.dialogsTarget),
                const SizedBox(height: 8),
                SegmentedButton<SessionMode>(
                  segments: [
                    ButtonSegment(
                      value: SessionMode.sewingMachine,
                      label: Text(l10n.dialogsSewingMachine),
                    ),
                    ButtonSegment(
                      value: SessionMode.embroideryModule,
                      label: Text(l10n.dialogsEmbroideryModule),
                      enabled: session.module != null,
                    ),
                  ],
                  selected: {_target},
                  onSelectionChanged: enabled
                      ? (s) => setState(() {
                          _target = s.first;
                          if (_candidates != null) {
                            _image = null;
                            _selectedCandidate = null;
                          }
                          _result = null;
                          _error = null;
                          _total = 0;
                        })
                      : null,
                ),
                const SizedBox(height: 16),
                Text(l10n.dialogsOperation),
                const SizedBox(height: 8),
                SegmentedButton<FirmwareOperation>(
                  segments: [
                    ButtonSegment(
                      value: FirmwareOperation.verify,
                      label: Text(l10n.dialogsVerify),
                    ),
                    ButtonSegment(
                      value: FirmwareOperation.upload,
                      label: Text(l10n.dialogsUpload),
                      enabled: uploadAvailable,
                    ),
                    ButtonSegment(
                      value: FirmwareOperation.download,
                      label: Text(l10n.dialogsDownload),
                    ),
                  ],
                  selected: {_operation},
                  onSelectionChanged: enabled
                      ? (s) => setState(() {
                          _operation = s.first;
                          _result = null;
                          _error = null;
                          _total = 0;
                        })
                      : null,
                ),
                if (!uploadAvailable)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(l10n.dialogsConnectFirmware),
                  ),
                const SizedBox(height: 16),
                if (!download)
                  OutlinedButton.icon(
                    onPressed: enabled ? _chooseFile : null,
                    icon: const Icon(Icons.folder_open),
                    label: Text(
                      _choosing
                          ? l10n.dialogsLoading
                          : l10n.dialogsSelectFirmwareFile,
                    ),
                  ),
                if (!download && _filename != null) Text(_filename!),
                if (!download && candidates != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    matching
                        ? l10n.dialogsVerifyCandidates(candidates.length)
                        : l10n.dialogsSelectCandidate(candidates.length),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    height: 220,
                    child: ListView.builder(
                      itemCount: candidates.length,
                      itemBuilder: (context, index) {
                        final candidate = candidates[index];
                        final selected = candidate == _selectedCandidate;
                        return Card(
                          child: ListTile(
                            selected: selected,
                            leading: Icon(
                              selected ? Icons.check_circle : Icons.memory,
                            ),
                            title: Text(_localizedModelLabel(candidate, l10n)),
                            subtitle: Text(
                              '${candidate.image.version} - ${candidate.language ?? l10n.dialogsLanguageIndependent}\n'
                              '${candidate.filename.split("/").last}',
                            ),
                            onTap:
                                enabled &&
                                    _operation == FirmwareOperation.upload
                                ? () => setState(() {
                                    _selectedCandidate = candidate;
                                    _image = candidate.image;
                                    _error = null;
                                    _result = null;
                                    _total = 0;
                                  })
                                : null,
                          ),
                        );
                      },
                    ),
                  ),
                ],
                if (!download && !matching && image != null)
                  Text(
                    '${image.version}${image.language == null ? "" : " / ${image.language}"}\n'
                    '${l10n.dialogsFirmwareImageStats(image.banks.length, image.payloadBytes, image.transferBytes)}',
                  ),
                if (!download && image?.isSnapshot == true)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(l10n.dialogsSnapshotWarning),
                  ),
                if (!matches)
                  Text(
                    candidates != null && candidates.isEmpty
                        ? l10n.dialogsNoTargetFirmware
                        : l10n.dialogsWrongFirmwareTarget,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                const SizedBox(height: 12),
                Text(
                  download
                      ? l10n.dialogsFirmwareDownloadDescription(bankRanges)
                      : l10n.dialogsFirmwareVerifyDescription,
                ),
                if (_running || _total > 0) ...[
                  const SizedBox(height: 16),
                  LinearProgressIndicator(value: progress),
                  const SizedBox(height: 8),
                  if (_detail != null) Text(_detail!),
                  if (progress != null)
                    Text(
                      l10n.dialogsFirmwareProgress(
                        (progress * 100).toStringAsFixed(1),
                        _done,
                        _total,
                        download
                            ? l10n.dialogsBytesDownloaded
                            : _operation == FirmwareOperation.upload
                            ? l10n.dialogsBytesProgrammed
                            : l10n.dialogsChecksumBytesProcessed,
                      ),
                    ),
                  if (eta != null)
                    Text(eta, style: Theme.of(context).textTheme.bodySmall),
                ],
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ],
                if (_result != null) ...[
                  const SizedBox(height: 12),
                  Text(_result!),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            // Live while a picker is open too, so a panel the platform
            // declines to show leaves a way out of the dialog.
            onPressed: _cancelling
                ? null
                : () {
                    if (_running) {
                      ref
                          .read(machineSessionProvider.notifier)
                          .cancelFirmware();
                      setState(() => _cancelling = true);
                    } else {
                      Navigator.pop(context);
                    }
                  },
            child: Text(
              _cancelling
                  ? l10n.dialogsCancelling
                  : _running
                  ? l10n.dialogsCancel
                  : l10n.dialogsClose,
            ),
          ),
          FilledButton(
            onPressed: canRun ? _run : null,
            child: Text(l10n.dialogsOk),
          ),
        ],
      ),
    );
  }
}
