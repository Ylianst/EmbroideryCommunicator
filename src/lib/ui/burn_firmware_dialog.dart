import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/app_localizations.dart';
import '../protocol/application_burner.dart';
import '../services/application_firmware.dart';
import '../services/transfer_eta.dart';
import '../state/session.dart';

/// Asks, and then burns [firmware] into the sewing machine.
Future<void> showBurnFirmwareDialog(
  BuildContext context,
  ApplicationFirmware firmware,
) => showDialog<void>(
  context: context,
  barrierDismissible: false,
  builder: (_) => BurnFirmwareDialog(firmware: firmware),
);

class BurnFirmwareDialog extends ConsumerStatefulWidget {
  const BurnFirmwareDialog({required this.firmware, super.key});

  final ApplicationFirmware firmware;

  @override
  ConsumerState<BurnFirmwareDialog> createState() => _BurnFirmwareDialogState();
}

class _BurnFirmwareDialogState extends ConsumerState<BurnFirmwareDialog> {
  late final AppLifecycleListener _lifecycle;

  /// Null before the first burn.
  BurnStage? _stage;
  bool _running = false;
  bool _cancelling = false;
  bool _finished = false;
  String? _error;
  String? _detail;

  /// Whether doing the same again can help.
  bool _retry = false;

  /// The machine has been left with part of the image in it.
  bool _unfinished = false;

  int _done = 0;
  int _total = 0;
  DateTime? _startedAt;

  /// Nothing may stop the burn now.
  bool get _committed =>
      _running &&
      (_stage == BurnStage.writing || _stage == BurnStage.verifying);

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onExitRequested: () async =>
          _committed ? AppExitResponse.cancel : AppExitResponse.exit,
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _burn() async {
    final l10n = AppLocalizations.of(context);
    final session = ref.read(machineSessionProvider.notifier);
    if (session.burnPort == null) {
      final relay = ref.read(machineSessionProvider).isConnected;
      setState(() {
        _error = relay ? l10n.burnErrorRelay : l10n.burnErrorNoPort;
        _detail = null;
        _retry = !relay;
      });
      return;
    }
    setState(() {
      _running = true;
      _cancelling = false;
      _error = null;
      _detail = null;
      _stage = BurnStage.checking;
      _total = 0;
    });
    String? error;
    String? detail;
    var retry = true;
    try {
      await session.burnApplication(
        ref.read(applicationFirmwareProvider(widget.firmware)),
        resume: _unfinished,
        cancelled: () => _cancelling,
        onStage: (stage) {
          if (!mounted) return;
          setState(() {
            _stage = stage;
            _done = 0;
            _total = 0;
            _startedAt = DateTime.now();
            if (stage == BurnStage.writing) _unfinished = true;
          });
        },
        onProgress: (done, total) {
          if (!mounted) return;
          // Once for every 0.1 %: a page is written every few milliseconds.
          final moved =
              _total != total || done * 1000 ~/ total != _done * 1000 ~/ total;
          _done = done;
          _total = total;
          if (moved) setState(() {});
        },
      );
      _unfinished = false;
      _finished = true;
    } on BurnException catch (e) {
      if (e.failure == BurnFailure.cancelled) {
        if (mounted) Navigator.pop(context);
        return;
      }
      error = _explain(l10n, e);
      // The installed version is part of the message instead.
      detail = e.failure == BurnFailure.incompatible ? null : e.detail;
      retry = switch (e.failure) {
        BurnFailure.incompatible ||
        BurnFailure.flash ||
        BurnFailure.notSewingMachine => false,
        _ => true,
      };
    } catch (e) {
      error = l10n.burnErrorLink;
      detail = '$e';
    }
    if (!mounted) return;
    setState(() {
      _running = false;
      _error = error;
      _detail = detail;
      _retry = retry;
    });
  }

  String _explain(AppLocalizations l10n, BurnException e) =>
      switch (e.failure) {
        BurnFailure.download => l10n.burnErrorDownload,
        BurnFailure.port => l10n.burnErrorPort,
        BurnFailure.noAnnouncement => l10n.burnErrorNoAnnouncement,
        BurnFailure.missedStart => l10n.burnErrorMissedStart,
        BurnFailure.notSewingMachine => l10n.burnErrorNotSewingMachine,
        BurnFailure.incompatible => [
          widget.firmware.isOriginal
              ? l10n.burnOriginalIncompatible(widget.firmware.version)
              : l10n.burnIncompatible(widget.firmware.version),
          if (e.detail.isNotEmpty) l10n.burnInstalled(e.detail),
        ].join('\n\n'),
        BurnFailure.flash => l10n.burnErrorFlash,
        BurnFailure.page => l10n.burnErrorPage,
        BurnFailure.checksum => l10n.burnErrorChecksum,
        BurnFailure.link || BurnFailure.cancelled => l10n.burnErrorLink,
      };

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return PopScope(
      canPop: !_running,
      child: AlertDialog(
        title: Text(l10n.burnMenuItem(widget.firmware.version)),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: _running
                  ? _progress(context, l10n)
                  : _error != null
                  ? _failure(context, l10n)
                  : [
                      Text(
                        _finished
                            ? l10n.burnDone(widget.firmware.version)
                            : widget.firmware.isOriginal
                            ? l10n.burnOriginalIntro(widget.firmware.version)
                            : l10n.burnIntro(widget.firmware.version),
                      ),
                    ],
            ),
          ),
        ),
        actions: _actions(l10n),
      ),
    );
  }

  List<Widget> _progress(BuildContext context, AppLocalizations l10n) {
    final done = _total == 0 ? null : _done / _total;
    final eta = transferEtaText(
      startedAt: _startedAt,
      done: _done,
      total: _total,
      localizations: l10n,
    );
    return [
      Text(switch (_stage!) {
        BurnStage.checking => l10n.burnChecking,
        BurnStage.downloading => l10n.burnDownloading,
        BurnStage.powerCycle => l10n.burnPowerCycle,
        BurnStage.preparing => l10n.burnPreparing,
        BurnStage.writing => l10n.burnWriting,
        BurnStage.verifying => l10n.burnVerifying,
      }),
      const SizedBox(height: 16),
      LinearProgressIndicator(value: done),
      if (done != null) ...[
        const SizedBox(height: 8),
        Text(l10n.burnProgress((done * 100).toStringAsFixed(1))),
        if (eta != null)
          Text(eta, style: Theme.of(context).textTheme.bodySmall),
      ],
      if (_committed) ...[const SizedBox(height: 16), Text(l10n.burnKeepOn)],
    ];
  }

  List<Widget> _failure(BuildContext context, AppLocalizations l10n) => [
    Text(
      _error!,
      style: TextStyle(color: Theme.of(context).colorScheme.error),
    ),
    if (_stage != null) ...[
      const SizedBox(height: 12),
      Text(_unfinished ? l10n.burnUnfinished : l10n.burnNothingWritten),
    ],
    if (_detail case final detail? when detail.isNotEmpty) ...[
      const SizedBox(height: 12),
      Text(detail, style: Theme.of(context).textTheme.bodySmall),
    ],
  ];

  List<Widget> _actions(AppLocalizations l10n) {
    void close() => Navigator.pop(context);
    if (_running) {
      return [
        TextButton(
          onPressed: _committed || _cancelling
              ? null
              : () => setState(() => _cancelling = true),
          child: Text(_cancelling ? l10n.dialogsCancelling : l10n.cancel),
        ),
      ];
    }
    if (_stage == null && _error == null) {
      return [
        TextButton(onPressed: close, child: Text(l10n.cancel)),
        FilledButton(onPressed: _burn, child: Text(l10n.burnProceed)),
      ];
    }
    return [
      if (_error != null && _retry)
        TextButton(onPressed: _burn, child: Text(l10n.burnTryAgain)),
      FilledButton(onPressed: close, child: Text(l10n.burnDismiss)),
    ];
  }
}
