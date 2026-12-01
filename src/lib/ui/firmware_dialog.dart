import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/models/enums.dart';
import '../domain/models/firmware_image.dart';
import '../domain/models/firmware_package.dart';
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
          _error = 'Could not load firmware: $error';
        });
      }
    } finally {
      if (mounted) setState(() => _choosing = false);
    }
  }

  Future<void> _run() async {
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
          setState(() => _error = 'Could not select output file: $error');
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
          title: const Text('Upload firmware?'),
          content: Text(
            'Upload ${_selectedCandidate?.label ?? "$_filename (${uploadImage.version}${uploadImage.language == null ? "" : ", ${uploadImage.language}"})"} '
            'to the ${_target == SessionMode.sewingMachine ? "sewing machine" : "embroidery module"}?\n\n'
            'Confirm that this is the correct image for your model and language. '
            'Model compatibility cannot be checked automatically.\n\n'
            '${uploadImage.isSnapshot ? "WARNING: This is a full candidate-bank snapshot, not an original vendor update. "
                      "It includes erased banks and captured writable/session state, which will also be programmed. "
                      "Its bank selection and compatibility are not proven. Use only for the same source machine "
                      "after further validation.\n\n" : ""}'
            'An interrupted or incorrect update can leave the target unable to start. '
            'Do not turn off or unplug the machine during programming. '
            'Afterward, power-cycle the sewing machine and reconnect.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Upload'),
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
      _detail = 'Selecting target';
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
          throw StateError('Firmware download returned no complete image');
        }
        _detail = 'Saving .BE snapshot';
        setState(() {});
        await XFile.fromData(data).saveTo(location.path);
        if (!mounted) return;
        saved =
            'Saved firmware snapshot (${data.length} bytes) to ${location.path}';
      }
      setState(() {
        _error = result.errorMessage;
        _result = result.success ? saved ?? result.response : null;
      });
    } catch (error) {
      if (mounted) setState(() => _error = 'Firmware operation failed: $error');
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
        ? transferEtaText(startedAt: _startedAt, done: _done, total: _total)
        : null;
    final bankRanges = _target == SessionMode.sewingMachine
        ? '20-3F and 50-5F (48 banks)'
        : '20-27 (8 banks)';
    // Only a transfer in progress holds the dialog shut. A file picker that
    // never appears must not be able to take the dialog with it.
    return PopScope(
      canPop: !_running,
      child: AlertDialog(
        title: const Text('Firmware'),
        content: SizedBox(
          width: 560,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('Target'),
                const SizedBox(height: 8),
                SegmentedButton<SessionMode>(
                  segments: [
                    const ButtonSegment(
                      value: SessionMode.sewingMachine,
                      label: Text('Sewing Machine'),
                    ),
                    ButtonSegment(
                      value: SessionMode.embroideryModule,
                      label: const Text('Embroidery Module'),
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
                const Text('Operation'),
                const SizedBox(height: 8),
                SegmentedButton<FirmwareOperation>(
                  segments: [
                    const ButtonSegment(
                      value: FirmwareOperation.verify,
                      label: Text('Verify'),
                    ),
                    ButtonSegment(
                      value: FirmwareOperation.upload,
                      label: const Text('Upload'),
                      enabled: uploadAvailable,
                    ),
                    const ButtonSegment(
                      value: FirmwareOperation.download,
                      label: Text('Download'),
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
                  const Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: Text('Connect to a machine to upload firmware.'),
                  ),
                const SizedBox(height: 16),
                if (!download)
                  OutlinedButton.icon(
                    onPressed: enabled ? _chooseFile : null,
                    icon: const Icon(Icons.folder_open),
                    label: Text(
                      _choosing ? 'Loading...' : 'Select .BE or .zip file',
                    ),
                  ),
                if (!download && _filename != null) Text(_filename!),
                if (!download && candidates != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    matching
                        ? 'Verify will automatically match all ${candidates.length} firmware images for this target.'
                        : 'Select the firmware to upload (${candidates.length} available).',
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
                            title: Text(candidate.modelLabel),
                            subtitle: Text(
                              '${candidate.image.version} - ${candidate.language ?? "Language independent"}\n'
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
                    '${image.banks.length} banks, ${image.payloadBytes} image bytes, '
                    '${image.transferBytes} programming bytes',
                  ),
                if (!download && image?.isSnapshot == true)
                  const Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: Text(
                      'WARNING: Full candidate-bank snapshot, not an original vendor update. '
                      'Contains erased banks and captured writable/session state. '
                      'Model compatibility and restoration behavior are unverified.',
                    ),
                  ),
                if (!matches)
                  Text(
                    candidates != null && candidates.isEmpty
                        ? 'The ZIP contains no firmware for this target.'
                        : 'The image is for the other target. Select the matching target or file.',
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                const SizedBox(height: 12),
                Text(
                  download
                      ? 'Downloads candidate banks $bankRanges as full 64 KiB records. '
                            'Includes erased banks and captured writable/session state; no trimming. '
                            'This is not an original vendor update or a complete memory backup. '
                            'Raw N reads are required; a failed or cancelled download saves no .BE image.'
                      : 'Verify uses the original growing-prefix byte sums, including an FF suffix '
                            'to the end of every partial bank. It is not a cryptographic check. '
                            'Upload checks the target flash status on every page; it does not add '
                            'the separate host checksum pass.',
                ),
                if (_running || _total > 0) ...[
                  const SizedBox(height: 16),
                  LinearProgressIndicator(value: progress),
                  const SizedBox(height: 8),
                  if (_detail != null) Text(_detail!),
                  if (progress != null)
                    Text(
                      '${(progress * 100).toStringAsFixed(1)}% ($_done / $_total '
                      '${download
                          ? "bytes downloaded"
                          : _operation == FirmwareOperation.upload
                          ? "bytes programmed"
                          : "checksum bytes processed"})',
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
                  ? 'Cancelling...'
                  : _running
                  ? 'Cancel'
                  : 'Close',
            ),
          ),
          FilledButton(
            onPressed: canRun ? _run : null,
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }
}
