import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/models/machine_settings.dart';
import '../l10n/app_localizations.dart';
import 'machine_settings_dialog.dart';

Future<void> showMotorDialog(BuildContext context) =>
    showDialog<void>(context: context, builder: (_) => const MotorDialog());

/// The motor speed of the sewing machine's setup menu, set as on the
/// machine's own screen: the number between two arrows that move it in tens,
/// and Reset to put it back to full speed.
///
/// It is read from the machine when the dialog opens, or once a machine is
/// connected. Apply needs one.
class MotorDialog extends ConsumerStatefulWidget {
  const MotorDialog({super.key});

  @override
  ConsumerState<MotorDialog> createState() => _MotorDialogState();
}

class _MotorDialogState extends ConsumerState<MotorDialog>
    with MachineSettingsDialogState {
  int _ceiling = MotorSpeed.usualCeiling;
  int _value = MotorSpeed.usualCeiling;

  /// The word the machine had, which decides the order the two bytes are
  /// written in.
  int? _read;

  @override
  Future<bool> readFromMachine() async {
    final bytes = await session.readMachineSettings(
      MotorSpeed.readAddress,
      MotorSpeed.readLength,
    );
    if (bytes == null) return false;
    final ceiling = MotorSpeed.ceilingFrom(bytes);
    final value = MotorSpeed.valueFrom(bytes, ceiling);
    if (!mounted) return true;
    setState(() {
      _ceiling = ceiling;
      _read = MotorSpeed.storedFrom(bytes);
      if (!isEdited) {
        _value = value;
      } else {
        _value = _value.clamp(MotorSpeed.minimum, ceiling);
      }
    });
    return true;
  }

  @override
  Future<bool> writeToMachine() =>
      session.writeMachineSettings(MotorSpeed.writes(_read ?? _value, _value));

  @override
  String appliedMessage(AppLocalizations l10n) => l10n.motorApplied('$_value');

  void _set(int value) => setState(() {
    _value = value;
    edited();
  });

  @override
  Widget build(BuildContext context) {
    watchSession();
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final slower = MotorSpeed.slower(_value);
    final faster = MotorSpeed.faster(_value, _ceiling);

    return AlertDialog(
      title: Text(l10n.motorTitle),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.speed, size: 36, color: theme.colorScheme.primary),
                const SizedBox(width: 16),
                IconButton.outlined(
                  iconSize: 36,
                  tooltip: l10n.motorSlower,
                  icon: const Icon(Icons.arrow_back),
                  onPressed: slower != null && !working
                      ? () => _set(slower)
                      : null,
                ),
                Container(
                  width: 120,
                  height: 56,
                  margin: const EdgeInsets.symmetric(horizontal: 8),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    border: Border.all(color: theme.colorScheme.outline),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Semantics(
                    label: l10n.motorTitle,
                    child: Text(
                      '$_value',
                      style: theme.textTheme.headlineSmall,
                    ),
                  ),
                ),
                IconButton.outlined(
                  iconSize: 36,
                  tooltip: l10n.motorFaster,
                  icon: const Icon(Icons.arrow_forward),
                  onPressed: faster != null && !working
                      ? () => _set(faster)
                      : null,
                ),
              ],
            ),
            const SizedBox(height: 16),
            Text(
              l10n.motorAbout('$_ceiling'),
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 8),
            statusLine(context),
          ],
        ),
      ),
      actions: actions(
        context,
        before: [
          TextButton(
            onPressed: working ? null : () => _set(_ceiling),
            child: Text(l10n.settingsReset),
          ),
        ],
      ),
    );
  }
}
