import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/models/machine_settings.dart';
import '../l10n/app_localizations.dart';
import 'machine_settings_dialog.dart';

Future<void> showGeneralSettingsDialog(BuildContext context) =>
    showDialog<void>(
      context: context,
      builder: (_) => const GeneralSettingsDialog(),
    );

/// The beeper, the sewing light and the Welcome screen of the sewing
/// machine's setup menu: for each thing the machine beeps for, whether it
/// does and how many times, and the light and the Welcome screen on or off.
///
/// They are read from the machine when the dialog opens, or once a machine is
/// connected, and Apply writes back only what was changed.
class GeneralSettingsDialog extends ConsumerStatefulWidget {
  const GeneralSettingsDialog({super.key});

  @override
  ConsumerState<GeneralSettingsDialog> createState() =>
      _GeneralSettingsDialogState();
}

class _GeneralSettingsDialogState extends ConsumerState<GeneralSettingsDialog>
    with MachineSettingsDialogState {
  /// What the machine had, and what the dialog has now. Null until read.
  Uint8List? _read;
  GeneralSettings? _settings;

  @override
  Future<bool> readFromMachine() async {
    final bytes = await session.readMachineSettings(
      GeneralSettings.address,
      GeneralSettings.length,
    );
    if (bytes == null) return false;
    if (mounted) {
      setState(() {
        _read = bytes;
        if (!isEdited) _settings = GeneralSettings(bytes);
      });
    }
    return true;
  }

  @override
  Future<bool> writeToMachine() async {
    final read = _read;
    final now = _settings?.bytes;
    if (read == null || now == null) return false;
    return session.writeMachineSettings([
      for (var i = 0; i < now.length; i++)
        if (now[i] != read[i]) (GeneralSettings.address + i, now[i]),
    ]);
  }

  @override
  String appliedMessage(AppLocalizations l10n) => l10n.generalApplied;

  void _change(void Function(GeneralSettings s) change) {
    final settings = _settings;
    if (settings == null) return;
    setState(() {
      change(settings);
      edited();
    });
  }

  static String _name(AppLocalizations l10n, BeepEvent e) => switch (e) {
    BeepEvent.stitchPattern => l10n.beepStitchPattern,
    BeepEvent.functions => l10n.beepFunctions,
    BeepEvent.feedDog => l10n.beepFeedDog,
    BeepEvent.upperThread => l10n.beepUpperThread,
    BeepEvent.lowerThread => l10n.beepLowerThread,
    BeepEvent.sewingFoot => l10n.beepSewingFoot,
    BeepEvent.bobbinWinder => l10n.beepBobbinWinder,
    BeepEvent.embroideryEnd => l10n.beepEmbroideryEnd,
  };

  @override
  Widget build(BuildContext context) {
    watchSession();
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final settings = _settings;
    final enabled = settings != null && !working;

    Widget onOff(String label, bool value, void Function(bool) set) => Row(
      children: [
        Expanded(child: Text(label, style: theme.textTheme.bodyLarge)),
        Switch(value: value, onChanged: enabled ? set : null),
      ],
    );

    return AlertDialog(
      title: Text(l10n.generalTitle),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.volume_up_outlined,
                          color: theme.colorScheme.primary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            l10n.generalBeeper,
                            style: theme.textTheme.titleMedium,
                          ),
                        ),
                        SizedBox(
                          width: 144,
                          child: Text(
                            l10n.generalBeepTimes,
                            textAlign: TextAlign.center,
                            style: theme.textTheme.labelMedium,
                          ),
                        ),
                      ],
                    ),
                    for (final e in BeepEvent.values)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                _name(l10n, e),
                                style: theme.textTheme.bodyLarge,
                              ),
                            ),
                            Switch(
                              value: settings?.beeps(e) ?? false,
                              onChanged: enabled
                                  ? (on) => _change((s) => s.setBeeps(e, on))
                                  : null,
                            ),
                            const SizedBox(width: 8),
                            SizedBox(
                              width: 136,
                              child: SegmentedButton<int>(
                                showSelectedIcon: false,
                                style: const ButtonStyle(
                                  visualDensity: VisualDensity.compact,
                                ),
                                segments: [
                                  for (final n in [1, 2, 3])
                                    ButtonSegment(value: n, label: Text('$n')),
                                ],
                                selected: {settings?.count(e) ?? 1},
                                onSelectionChanged: enabled
                                    ? (n) => _change(
                                        (s) => s.setCount(e, n.single),
                                      )
                                    : null,
                              ),
                            ),
                          ],
                        ),
                      ),
                    const Divider(height: 24),
                    onOff(
                      l10n.generalLight,
                      settings?.light ?? false,
                      (on) => _change((s) => s.light = on),
                    ),
                    onOff(
                      l10n.generalStartScreen,
                      settings?.startScreen ?? false,
                      (on) => _change((s) => s.startScreen = on),
                    ),
                    const SizedBox(height: 16),
                    Text(l10n.generalAbout, style: theme.textTheme.bodyMedium),
                    const SizedBox(height: 8),
                    Text(
                      l10n.generalAtSwitchOn,
                      style: theme.textTheme.bodyMedium,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            statusLine(context),
          ],
        ),
      ),
      actions: actions(context),
    );
  }
}
