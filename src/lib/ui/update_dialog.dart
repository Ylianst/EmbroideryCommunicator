import 'package:desktop_updater/desktop_updater.dart';
import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../services/update_service.dart';

/// Shows the check-for-updates dialog. Safe to call on any platform; it is a
/// no-op when self-update is unsupported.
Future<void> showUpdateDialog(BuildContext context) {
  return showDialog(
    context: context,
    builder: (context) => const UpdateDialog(),
  );
}

/// Dialog that lets the user check for updates, download, and install them.
class UpdateDialog extends StatefulWidget {
  const UpdateDialog({super.key});

  @override
  State<UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<UpdateDialog> {
  final _controller = UpdateService.instance.controller;
  bool _checking = false;
  String _status = '';
  bool _checkedOnce = false;

  @override
  void initState() {
    super.initState();
    _controller?.addListener(_onStateChanged);
    // Start an immediate check when the dialog opens, after the first frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _checkForUpdates();
    });
  }

  @override
  void dispose() {
    _controller?.removeListener(_onStateChanged);
    super.dispose();
  }

  void _onStateChanged() {
    if (!mounted) return;
    setState(() {});
  }

  Future<void> _checkForUpdates() async {
    if (_controller == null || _checking) return;
    final l10n = AppLocalizations.of(context);
    setState(() {
      _checking = true;
      _status = l10n.dialogsCheckingUpdates;
    });
    try {
      final result = await _controller.checkForUpdates();
      if (!mounted) return;
      setState(() {
        _checkedOnce = true;
        _status = switch (result) {
          ManualUpdateCheckAvailable(:final descriptor) =>
            l10n.dialogsUpdateAvailable(descriptor.version.toString()),
          ManualUpdateCheckFreshInstallRequired(:final descriptor) =>
            l10n.dialogsUpdateManual(descriptor.version.toString()),
          ManualUpdateCheckBlockedBySupportPolicy(:final descriptor) =>
            l10n.dialogsUpdateBlocked(descriptor.version.toString()),
          ManualUpdateCheckUpToDate() =>
            l10n.dialogsUpToDate,
          ManualUpdateCheckFailed(:final error) =>
            l10n.dialogsUpdateCheckFailed(error.toString()),
        };
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _checkedOnce = true;
        _status = l10n.dialogsUpdateCheckFailed(e.toString());
      });
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _downloadUpdate() async {
    if (_controller == null) return;
    final l10n = AppLocalizations.of(context);
    setState(() => _status = l10n.dialogsDownloadingUpdate);
    try {
      await _controller.downloadUpdate();
      if (!mounted) return;
      setState(() => _status = l10n.dialogsUpdateDownloaded);
    } catch (e) {
      if (!mounted) return;
      setState(() => _status = l10n.dialogsDownloadFailed(e.toString()));
    }
  }

  Future<void> _installUpdate() async {
    if (_controller == null) return;
    try {
      await _controller.restartApp();
    } catch (e) {
      if (!mounted) return;
      setState(() => _status = AppLocalizations.of(context).dialogsInstallFailed(e.toString()));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final state = _controller?.state;
    final isDownloading = state is UpdateDownloading;
    final isReadyToInstall = state is UpdateReadyToInstall;
    final canDownload =
        state is UpdateAvailable || state is UpdateBlockedBySupportPolicy;

    double? progress;
    if (state is UpdateDownloading && state.totalBytes > 0) {
      progress = state.receivedBytes / state.totalBytes;
    }

    final logPath = UpdateService.instance.logPath;

    return AlertDialog(
      title: Text(l10n.dialogsCheckUpdates),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(_status),
            if (isDownloading) ...[
              const SizedBox(height: 12),
              LinearProgressIndicator(value: progress),
            ],
            if (_checking) ...[
              const SizedBox(height: 12),
              const LinearProgressIndicator(),
            ],
            if ((isReadyToInstall || state is UpdateInstalling) &&
                logPath != null) ...[
              const SizedBox(height: 12),
              SelectableText(
                l10n.dialogsDiagnosticsLog(logPath),
                style: const TextStyle(fontSize: 11),
              ),
            ],
          ],
        ),
      ),
      actions: [
        if (canDownload && !isDownloading)
          TextButton(
            onPressed: _downloadUpdate,
            child: Text(l10n.dialogsDownload),
          ),
        if (isReadyToInstall)
          TextButton(
            onPressed: _installUpdate,
            child: Text(l10n.dialogsInstallRestart),
          ),
        if (!_checking && _checkedOnce && !canDownload && !isReadyToInstall)
          TextButton(
            onPressed: _checkForUpdates,
            child: Text(l10n.dialogsCheckAgain),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.dialogsClose),
        ),
      ],
    );
  }
}
