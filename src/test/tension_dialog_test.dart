import 'package:embroidery_communicator/app.dart';
import 'package:embroidery_communicator/domain/models/upper_tension.dart';
import 'package:embroidery_communicator/l10n/app_localizations.dart';
import 'package:embroidery_communicator/protocol/machine_controller.dart';
import 'package:embroidery_communicator/protocol/protocol_timing.dart';
import 'package:embroidery_communicator/state/session.dart';
import 'package:embroidery_communicator/ui/tension_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_machine.dart';

void main() {
  late FakeMachine machine;
  late ProviderContainer container;

  void setVersion(String version) => machine.memory.addAll({
    for (final (i, c) in '$version\x00English\x00'.codeUnits.indexed)
      0x200100 + i: c,
    0x57FF80: 0xB4,
    0x57FF81: 0xA5,
  });

  setUp(() {
    machine = FakeMachine();
    setVersion('NMMV05.06');
    machine.memory[UpperTension.address] = 0x0C;
    container = ProviderContainer(
      overrides: [
        transportFactoryProvider.overrideWithValue(
          (port, {baudRate = 19200}) => machine,
        ),
        protocolTimingProvider.overrideWithValue(ProtocolTiming.fast),
        controllerTimingProvider.overrideWithValue(ControllerTiming.fast),
      ],
    );
  });
  tearDown(() => container.dispose());

  /// Pumps, letting the fake machine answer, until [found] is on screen.
  Future<void> until(WidgetTester tester, Finder found) async {
    await tester.runAsync(() async {
      for (var i = 0; i < 500 && found.evaluate().isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump(const Duration(milliseconds: 10));
      }
    });
    expect(found, findsWidgets);
  }

  Future<void> openDialog(WidgetTester tester, {bool connect = true}) async {
    if (connect) {
      await tester.runAsync(
        () => container.read(machineSessionProvider.notifier).connect('COM9'),
      );
      expect(container.read(machineSessionProvider).isConnected, isTrue);
    }
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showTensionDialog(context),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  VoidCallback? onPressed(WidgetTester tester, String label) => tester
      .widget<ButtonStyleButton>(
        find.ancestor(
          of: find.text(label),
          matching: find.bySubtype<ButtonStyleButton>(),
        ),
      )
      .onPressed;

  String shown(WidgetTester tester) => tester
      .widget<Semantics>(
        find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.label == 'Upper Thread Tension',
        ),
      )
      .properties
      .value!;

  test('shows the value as the machine does', () {
    expect(
      [for (final v in [0, 5, 8, 9, 14, 16]) UpperTension.shown(v, 'en')],
      ['−2', '−0.75', '0', '+0.25', '+1.5', '+2'],
    );
    expect(UpperTension.shown(10, 'de'), '+0,5');
    expect(UpperTension.fromByte(0xFF), UpperTension.middle);
    expect(UpperTension.fromByte(0x10), 16);
  });

  testWidgets('is in the Machine Settings menu', (tester) async {
    await tester.pumpWidget(
      const ProviderScope(child: EmbroideryCommunicatorApp()),
    );
    await tester.pump();
    await tester.tap(find.widgetWithText(SubmenuButton, 'Machine Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(MenuItemButton, 'Tension Setting'));
    await tester.pumpAndSettle();
    expect(find.text('Upper Thread Tension'), findsWidgets);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('can be moved without a machine, but not applied', (
    tester,
  ) async {
    await openDialog(tester, connect: false);
    expect(shown(tester), '0');
    expect(find.textContaining('Not connected'), findsOneWidget);
    expect(onPressed(tester, 'Apply'), isNull);
    expect(onPressed(tester, 'Cancel'), isNotNull);

    for (var i = 0; i < 10; i++) {
      await tester.tap(find.byTooltip('More tension'));
      await tester.pump();
    }
    expect(shown(tester), '+2');
    await tester.tap(find.byTooltip('Less tension'));
    await tester.pump();
    expect(shown(tester), '+1.75');
    await tester.tap(find.text('Reset'));
    await tester.pump();
    expect(shown(tester), '0');

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.byType(TensionDialog), findsNothing);
    expect(machine.commandLog.where((c) => c.startsWith('Z')), isEmpty);
  });

  testWidgets('reads the machine and writes what was chosen', (tester) async {
    await openDialog(tester);
    await until(tester, find.textContaining('not sewing'));
    expect(shown(tester), '+1');
    expect(onPressed(tester, 'Apply'), isNotNull);

    await tester.tap(find.byTooltip('More tension'));
    await tester.pump();
    await tester.tap(find.byTooltip('More tension'));
    await tester.pump();
    expect(shown(tester), '+1.5');
    await tester.tap(find.text('Apply'));
    await until(tester, find.text('Upper thread tension set to +1.5'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(TensionDialog), findsNothing);
    expect(machine.memory[UpperTension.address], 0x0E);
    // The module's session ended, and the sewing machine seen to be the one
    // answering, before anything was written.
    final z = machine.commandLog.indexOf('Z57FF8F0E');
    expect(z, greaterThan(0));
    expect(machine.commandLog.sublist(0, z), contains('R57FF80'));
    expect(container.read(machineSessionProvider).busy, isFalse);
  });

  testWidgets('takes a byte the machine would not use for the middle', (
    tester,
  ) async {
    machine.memory[UpperTension.address] = 0xFF;
    await openDialog(tester);
    await until(tester, find.textContaining('not sewing'));
    expect(shown(tester), '0');
  });

  testWidgets('does not write flash for a value it has already', (
    tester,
  ) async {
    await openDialog(tester);
    await until(tester, find.textContaining('not sewing'));
    await tester.tap(find.text('Apply'));
    await until(tester, find.text('Upper thread tension set to +1'));
    expect(machine.commandLog.where((c) => c.startsWith('Z')), isEmpty);
  });

  testWidgets('says so when the machine does not keep the value', (
    tester,
  ) async {
    machine.onCommand = (command) {
      // The byte reads back as it was.
      if (command.startsWith('Z')) {
        machine.onCommand = (c) {
          if (c == 'r57FF8F') machine.memory[UpperTension.address] = 0x0C;
        };
      }
    };
    await openDialog(tester);
    await until(tester, find.textContaining('not sewing'));
    await tester.tap(find.byTooltip('Less tension'));
    await tester.pump();
    await tester.tap(find.text('Apply'));
    await until(tester, find.text('The machine did not take the setting.'));
    expect(find.byType(TensionDialog), findsOneWidget);
    expect(onPressed(tester, 'Apply'), isNotNull);
  });

  testWidgets('leaves other machines alone', (tester) async {
    setVersion('XYZV01.00');
    await openDialog(tester);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump();
    expect(find.textContaining('NMMV firmware'), findsOneWidget);
    expect(onPressed(tester, 'Apply'), isNull);
    expect(
      await container.read(machineSessionProvider.notifier).readUpperTension(),
      isNull,
    );
    expect(machine.commandLog.where((c) => c.startsWith('r57FF8F')), isEmpty);
  });
}
