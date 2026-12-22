import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/app_localizations.dart';
import '../state/session.dart';

/// What the dialogs of the Machine Settings menu have in common.
///
/// Each one reads its setting from the machine when it opens, or once a
/// machine is connected, and has Cancel and Apply; Apply needs a machine
/// whose settings can be changed, and the setting to have been read from it,
/// so that nothing is written that the person has not seen. The state supplies [readFromMachine],
/// [writeToMachine] and [appliedMessage], and calls [edited] when the person
/// changes something.
mixin MachineSettingsDialogState<W extends ConsumerStatefulWidget>
    on ConsumerState<W> {
  /// Whether the machine has been asked since it was connected. Once is
  /// enough: a read that failed is not tried again by itself, or every
  /// change of the session would try it.
  bool _asked = false;

  /// Whether the person has changed the setting. A value read later does not
  /// replace theirs.
  bool _edited = false;

  /// Whether the setting has been read from the connected machine.
  bool _loaded = false;
  bool _reading = false;
  bool _applying = false;
  String? _error;

  MachineSessionNotifier get session =>
      ref.read(machineSessionProvider.notifier);

  /// Whether the person has changed the setting.
  bool get isEdited => _edited;

  /// Whether the machine is being read or written.
  bool get working => _reading || _applying;

  /// Reads the setting and, unless [isEdited], shows it. False if it could
  /// not be read.
  Future<bool> readFromMachine();

  /// Writes the setting. False if the machine did not take it.
  Future<bool> writeToMachine();

  /// What the snack bar says once it has been applied.
  String appliedMessage(AppLocalizations l10n);

  /// What the status line says when the machine's firmware does not have
  /// the setting, or null if every firmware has it.
  String? firmwareNeeded(AppLocalizations l10n) => null;

  /// Whether the connected machine's firmware has the setting.
  bool get firmwareHas => true;

  bool get _canChange => session.canChangeSettings && firmwareHas;

  /// Records that the person has changed the setting; call it inside
  /// setState.
  void edited() {
    _edited = true;
    _error = null;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _readIfPossible());
  }

  Future<void> _readIfPossible() async {
    if (!mounted || _asked || _edited || working) return;
    if (!_canChange) return;
    _asked = true;
    setState(() {
      _reading = true;
      _error = null;
    });
    final ok = await readFromMachine();
    if (!mounted) return;
    final l10n = AppLocalizations.of(context);
    setState(() {
      _reading = false;
      _loaded = ok;
      if (!ok) _error = l10n.settingsUnreadable;
    });
  }

  Future<void> _apply() async {
    final l10n = AppLocalizations.of(context);
    setState(() {
      _applying = true;
      _error = null;
    });
    final ok = await writeToMachine();
    if (!mounted) return;
    if (!ok) {
      setState(() {
        _applying = false;
        _error = l10n.settingsFailed;
      });
      return;
    }
    final messenger = ScaffoldMessenger.maybeOf(context);
    Navigator.of(context).pop();
    messenger?.showSnackBar(SnackBar(content: Text(appliedMessage(l10n))));
  }

  /// Watches the session, so the dialog reads the setting once a machine is
  /// connected; call it at the top of build.
  void watchSession() {
    ref.watch(machineSessionProvider);
    ref.listen(machineSessionProvider, (_, next) {
      // Another machine may be connected next time.
      if (!next.isConnected) _asked = _loaded = false;
      scheduleMicrotask(_readIfPossible);
    });
  }

  /// The line under the setting: why Apply is gray, what is going on, or
  /// what went wrong.
  Widget statusLine(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final state = ref.read(machineSessionProvider);
    final String status;
    var bad = false;
    if (!state.isConnected) {
      status = l10n.settingsNotConnected;
    } else if (!session.canSew) {
      status = l10n.settingsNeedsSerial;
    } else if (!(state.sewing?.version.startsWith('NMMV') ?? false)) {
      status = l10n.settingsWrongMachine;
    } else if (!firmwareHas) {
      status = firmwareNeeded(l10n) ?? l10n.settingsWrongMachine;
    } else if (_reading) {
      status = l10n.settingsReading;
    } else if (_error case final error?) {
      status = error;
      bad = true;
    } else if (state.busy && !_applying) {
      status = l10n.machineBusy;
    } else {
      status = l10n.settingsNotSewing;
    }
    return Text(
      status,
      style: theme.textTheme.bodyMedium!.copyWith(
        color: bad ? theme.colorScheme.error : null,
      ),
    );
  }

  /// Cancel and Apply, after [before].
  List<Widget> actions(BuildContext context, {List<Widget> before = const []}) {
    final l10n = AppLocalizations.of(context);
    return [
      ...before,
      TextButton(
        onPressed: _applying ? null : () => Navigator.of(context).pop(),
        child: Text(l10n.cancel),
      ),
      FilledButton(
        onPressed: _canChange && _loaded && !working
            ? () => unawaited(_apply())
            : null,
        child: Text(l10n.settingsApply),
      ),
    ];
  }
}
