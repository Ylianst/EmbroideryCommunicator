import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/models/machine_settings.dart';
import '../l10n/app_localizations.dart';
import 'machine_settings_dialog.dart';

Future<void> showHoopGuardDialog(BuildContext context) =>
    showDialog<void>(context: context, builder: (_) => const HoopGuardDialog());

/// The hoop's two guard times: how much longer than the machine's own to
/// wait between the needle coming out and the hoop moving, and between the
/// hoop stopping and the needle going back in. They can be made longer than
/// the machine's own and not shorter, and need the V5.07 firmware.
class HoopGuardDialog extends ConsumerStatefulWidget {
  const HoopGuardDialog({super.key});

  @override
  ConsumerState<HoopGuardDialog> createState() => _HoopGuardDialogState();
}

class _HoopGuardDialogState extends ConsumerState<HoopGuardDialog>
    with MachineSettingsDialogState {
  int _before = 0;
  int _after = 0;

  @override
  bool get firmwareHas => session.hasHoopGuard;

  @override
  String? firmwareNeeded(AppLocalizations l10n) => l10n.hoopGuardNeedsFirmware;

  @override
  Future<bool> readFromMachine() async {
    final bytes = await session.readMachineSettings(
      HoopGuard.readAddress,
      HoopGuard.readLength,
    );
    if (bytes == null) return false;
    if (!mounted) return true;
    setState(() {
      if (!isEdited) {
        _before = HoopGuard.fromByte(bytes[0]);
        _after = HoopGuard.fromByte(bytes[1]);
      }
    });
    return true;
  }

  @override
  Future<bool> writeToMachine() => session.writeMachineSettings([
    (HoopGuard.beforeAddress, _before),
    (HoopGuard.afterAddress, _after),
  ]);

  @override
  String appliedMessage(AppLocalizations l10n) => l10n.hoopGuardApplied;

  void _set(void Function() change) => setState(() {
    change();
    edited();
  });

  Widget _row(
    BuildContext context, {
    required IconData icon,
    required String label,
    required int value,
    required void Function(int) onChanged,
  }) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final less = HoopGuard.less(value);
    final more = HoopGuard.more(value);
    return Row(
      children: [
        Icon(icon, size: 28, color: theme.colorScheme.primary),
        const SizedBox(width: 12),
        Expanded(child: Text(label, style: theme.textTheme.titleSmall)),
        IconButton.outlined(
          tooltip: l10n.hoopGuardShorter,
          icon: const Icon(Icons.remove),
          onPressed: less != null && !working ? () => onChanged(less) : null,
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
            child: Text(
              l10n.hoopGuardMs('+$value'),
              style: theme.textTheme.titleMedium,
            ),
          ),
        ),
        IconButton.outlined(
          tooltip: l10n.hoopGuardLonger,
          icon: const Icon(Icons.add),
          onPressed: more != null && !working ? () => onChanged(more) : null,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    watchSession();
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);

    return AlertDialog(
      title: Text(l10n.hoopGuardTitle),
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
                    _row(
                      context,
                      icon: Icons.north,
                      label: l10n.hoopGuardBefore,
                      value: _before,
                      onChanged: (v) => _set(() => _before = v),
                    ),
                    const SizedBox(height: 12),
                    _row(
                      context,
                      icon: Icons.south,
                      label: l10n.hoopGuardAfter,
                      value: _after,
                      onChanged: (v) => _set(() => _after = v),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      l10n.hoopGuardAbout('${HoopGuard.most}'),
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
      actions: actions(
        context,
        before: [
          TextButton(
            onPressed: working ? null : () => _set(() => _before = _after = 0),
            child: Text(l10n.settingsReset),
          ),
        ],
      ),
    );
  }
}
