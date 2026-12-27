import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/models/machine_settings.dart';
import '../l10n/app_localizations.dart';
import 'machine_settings_dialog.dart';

Future<void> showMotorDialog(BuildContext context) =>
    showDialog<void>(context: context, builder: (_) => const MotorDialog());

/// The motor speed of the sewing machine's setup menu, set as on the
/// machine's own screen: the number between two arrows that move it in tens,
/// and Reset to put it back to full speed. Under it are the two limits for
/// embroidery sent from this program, which need the V5.09 firmware.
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

  int _cap = SewingLimits.noCap;
  int _fullSpeed = SewingLimits.usualFullSpeed;

  /// The two limits as the machine had them. One that has not been changed
  /// is not written, so that a blank byte stays blank.
  int _readCap = SewingLimits.noCap;
  int _readFullSpeed = SewingLimits.usualFullSpeed;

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
      if (session.hasSewingLimits) {
        _readCap = SewingLimits.capFromByte(
          bytes[SewingLimits.capAddress - MotorSpeed.readAddress],
        );
        _readFullSpeed = SewingLimits.fullSpeedFromByte(
          bytes[SewingLimits.fullSpeedAddress - MotorSpeed.readAddress],
        );
        if (!isEdited) {
          _cap = _readCap;
          _fullSpeed = _readFullSpeed;
        }
      }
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
  Future<bool> writeToMachine() => session.writeMachineSettings([
    ...MotorSpeed.writes(_read ?? _value, _value),
    if (_capChanged) (SewingLimits.capAddress, _cap),
    if (_fullSpeedChanged) (SewingLimits.fullSpeedAddress, _fullSpeed),
  ]);

  bool get _capChanged => session.hasSewingLimits && _cap != _readCap;
  bool get _fullSpeedChanged =>
      session.hasSewingLimits && _fullSpeed != _readFullSpeed;

  @override
  String appliedMessage(AppLocalizations l10n) =>
      _capChanged || _fullSpeedChanged
      ? l10n.motorLimitsApplied
      : l10n.motorApplied('$_value');

  void _change(void Function() change) => setState(() {
    change();
    edited();
  });

  void _set(int value) => _change(() => _value = value);

  /// One of the two limits: its name, its value between two buttons, and
  /// what it does.
  Widget _limit(
    BuildContext context, {
    required String label,
    required String value,
    required String about,
    required String lessTip,
    required String moreTip,
    required VoidCallback? less,
    required VoidCallback? more,
  }) {
    final theme = Theme.of(context);
    final can = session.hasSewingLimits && !working;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: Text(label, style: theme.textTheme.titleSmall)),
            IconButton.outlined(
              tooltip: lessTip,
              icon: const Icon(Icons.remove),
              onPressed: can ? less : null,
            ),
            Container(
              width: 96,
              height: 44,
              margin: const EdgeInsets.symmetric(horizontal: 8),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                border: Border.all(color: theme.colorScheme.outline),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Semantics(
                label: label,
                child: Text(value, style: theme.textTheme.titleMedium),
              ),
            ),
            IconButton.outlined(
              tooltip: moreTip,
              icon: const Icon(Icons.add),
              onPressed: can ? more : null,
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(about, style: theme.textTheme.bodySmall),
      ],
    );
  }

  List<Widget> _limits(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final lower = SewingLimits.lowerCap(_cap);
    final higher = SewingLimits.higherCap(_cap);
    final shorter = SewingLimits.shorter(_fullSpeed);
    final longer = SewingLimits.longer(_fullSpeed);
    return [
      Text(l10n.motorLimitsTitle, style: theme.textTheme.titleMedium),
      if (session.canChangeSettings && !session.hasSewingLimits) ...[
        // Up here, as the end of the dialog can be out of sight.
        const SizedBox(height: 4),
        Text(l10n.motorLimitsNeedFirmware, style: theme.textTheme.bodyMedium),
      ],
      const SizedBox(height: 8),
      _limit(
        context,
        label: l10n.motorCap,
        value: l10n.motorCapValue('$_cap'),
        about: l10n.motorCapAbout,
        lessTip: l10n.motorCapLower,
        moreTip: l10n.motorCapHigher,
        less: lower == null ? null : () => _change(() => _cap = lower),
        more: higher == null ? null : () => _change(() => _cap = higher),
      ),
      const SizedBox(height: 12),
      _limit(
        context,
        label: l10n.motorFullSpeed,
        value: l10n.motorFullSpeedValue('$_fullSpeed'),
        about: l10n.motorFullSpeedAbout('${SewingLimits.usualFullSpeed}'),
        lessTip: l10n.hoopGuardShorter,
        moreTip: l10n.hoopGuardLonger,
        less: shorter == null
            ? null
            : () => _change(() => _fullSpeed = shorter),
        more: longer == null ? null : () => _change(() => _fullSpeed = longer),
      ),
    ];
  }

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
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.speed,
                          size: 36,
                          color: theme.colorScheme.primary,
                        ),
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
                            border: Border.all(
                              color: theme.colorScheme.outline,
                            ),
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
                    const Divider(height: 32),
                    ..._limits(context),
                  ],
                ),
              ),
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
            onPressed: working
                ? null
                : () => _change(() {
                    _value = _ceiling;
                    _cap = SewingLimits.noCap;
                    _fullSpeed = SewingLimits.usualFullSpeed;
                  }),
            child: Text(l10n.settingsReset),
          ),
        ],
      ),
    );
  }
}
