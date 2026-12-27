import 'package:embroidery_communicator/app.dart';
import 'package:embroidery_communicator/domain/models/machine_settings.dart';
import 'package:embroidery_communicator/l10n/app_localizations.dart';
import 'package:embroidery_communicator/protocol/machine_controller.dart';
import 'package:embroidery_communicator/protocol/protocol_timing.dart';
import 'package:embroidery_communicator/state/session.dart';
import 'package:embroidery_communicator/ui/general_settings_dialog.dart';
import 'package:embroidery_communicator/ui/hoop_guard_dialog.dart';
import 'package:embroidery_communicator/ui/motor_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_machine.dart';

void main() {
  late FakeMachine machine;
  late ProviderContainer container;

  /// The machine's settings as its "return to basic setting" leaves them,
  /// from H'57EFC6: the Welcome screen and the light on, and the beeper.
  const basic = [
    0x01, 0x01, // start screen, light
    0x00, 0x01, // pair 0, not on the beeper screen
    0x00, 0x01, // stitch pattern
    0x00, 0x01, // functions
    0x01, 0x02, // feed dog
    0x00, 0x01, // upper thread
    0x00, 0x03, // lower thread
    0x01, 0x02, // sewing foot
    0x01, 0x02, // bobbin winder
    0x01, 0x02, // embroidery end
  ];

  setUp(() {
    machine = FakeMachine();
    machine.memory.addAll({
      for (final (i, c) in 'NMMV05.06\x00English\x00'.codeUnits.indexed)
        0x200100 + i: c,
      0x57FF80: 0xB4,
      0x57FF81: 0xA5,
      // The ceiling, 880, and the setting, 500.
      0x57FF8A: 0x03,
      0x57FF8B: 0x70,
      0x57FF94: 0x01,
      0x57FF95: 0xF4,
      // The guard times, blank as on a machine that has never had them.
      0x57FF96: 0xFF,
      0x57FF97: 0xFF,
      // And the two limits.
      0x57FF98: 0xFF,
      0x57FF99: 0xFF,
      for (final (i, b) in basic.indexed) GeneralSettings.address + i: b,
    });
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

  /// The machine given firmware [version] in place of 5.06.
  void firmware(String version) {
    for (final (i, c) in version.codeUnits.indexed) {
      machine.memory[0x200100 + i] = c;
    }
  }

  Iterable<String> flashWrites() =>
      machine.commandLog.where((c) => c.startsWith('Z'));

  Future<void> until(WidgetTester tester, Finder found) async {
    await tester.runAsync(() async {
      for (var i = 0; i < 500 && found.evaluate().isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump(const Duration(milliseconds: 10));
      }
    });
    expect(found, findsWidgets);
  }

  Future<void> openDialog(
    WidgetTester tester,
    Future<void> Function(BuildContext) show, {
    bool connect = true,
  }) async {
    tester.view
      ..physicalSize = const Size(1200, 1100)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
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
                onPressed: () => show(context),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    if (connect) await until(tester, find.textContaining('not sewing'));
  }

  VoidCallback? onPressed(WidgetTester tester, Finder button) => tester
      .widget<ButtonStyleButton>(
        find.ancestor(
          of: button,
          matching: find.bySubtype<ButtonStyleButton>(),
        ),
      )
      .onPressed;

  /// The row of the General dialog that [label] names.
  Finder row(String label) =>
      find.ancestor(of: find.text(label), matching: find.byType(Row)).first;

  Switch switchOf(WidgetTester tester, String label) => tester.widget<Switch>(
    find.descendant(of: row(label), matching: find.byType(Switch)),
  );

  int countOf(WidgetTester tester, String label) => tester
      .widget<SegmentedButton<int>>(
        find.descendant(
          of: row(label),
          matching: find.byType(SegmentedButton<int>),
        ),
      )
      .selected
      .single;

  group('motor speed', () {
    test('moves as the machine screen does', () {
      expect(MotorSpeed.slower(110), 100);
      expect(MotorSpeed.slower(105), isNull);
      expect(MotorSpeed.faster(870, 880), 880);
      expect(MotorSpeed.faster(875, 880), isNull);
    });

    test('writes the two bytes so the word between is never faster', () {
      // 500 to 880: low first leaves H'0170 between, not H'03F4.
      expect(MotorSpeed.writes(0x01F4, 0x0370), [
        (0x57FF95, 0x70),
        (0x57FF94, 0x03),
      ]);
      // 880 to 500: high first leaves H'0170 between.
      expect(MotorSpeed.writes(0x0370, 0x01F4), [
        (0x57FF94, 0x01),
        (0x57FF95, 0xF4),
      ]);
    });

    testWidgets('reads the machine and writes what was chosen', (tester) async {
      await openDialog(tester, showMotorDialog);
      expect(find.text('500'), findsOneWidget);
      expect(find.textContaining('880 is full speed'), findsOneWidget);

      await tester.tap(find.byTooltip('Faster'));
      await tester.pump();
      await tester.tap(find.byTooltip('Faster'));
      await tester.pump();
      expect(find.text('520'), findsOneWidget);
      await tester.tap(find.text('Apply'));
      await until(tester, find.text('Motor speed set to 520'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(MotorDialog), findsNothing);
      expect(machine.memory[0x57FF94], 0x02);
      expect(machine.memory[0x57FF95], 0x08);
      expect(flashWrites(), ['Z57FF9508', 'Z57FF9402']);
    });

    testWidgets('stops at 100 and at full speed, and resets to full', (
      tester,
    ) async {
      machine.memory
        ..[0x57FF94] = 0x00
        ..[0x57FF95] = 0x6E; // 110
      await openDialog(tester, showMotorDialog);
      final slower = find.byTooltip('Slower');
      await tester.tap(slower);
      await tester.pump();
      expect(find.text('100'), findsOneWidget);
      expect(onPressed(tester, slower), isNull);

      await tester.tap(find.text('Reset'));
      await tester.pump();
      expect(find.text('880'), findsOneWidget);
      expect(onPressed(tester, find.byTooltip('Faster')), isNull);
    });

    test('keeps the limits as the firmware does', () {
      expect(SewingLimits.capFromByte(0xFF), 100);
      expect(SewingLimits.capFromByte(29), 100);
      expect(SewingLimits.capFromByte(30), 30);
      expect(SewingLimits.fullSpeedFromByte(0xFF), 12);
      expect(SewingLimits.fullSpeedFromByte(1), 12);
      expect(SewingLimits.fullSpeedFromByte(2), 2);
      expect(SewingLimits.lowerCap(30), isNull);
      expect(SewingLimits.higherCap(100), isNull);
      expect(SewingLimits.shorter(2), isNull);
      expect(SewingLimits.longer(12), isNull);
      expect(SewingLimits.supportedBy('NMMV05.09'), isTrue);
      expect(SewingLimits.supportedBy('NMMV05.08'), isFalse);
      expect(SewingLimits.supportedBy('NMMV06.00'), isTrue);
      expect(SewingLimits.supportedBy('NMMV03.01'), isFalse);
    });

    testWidgets('sets the two limits with the 5.09 firmware', (tester) async {
      firmware('NMMV05.09');
      await openDialog(tester, showMotorDialog);
      expect(find.text('100%'), findsOneWidget);
      expect(find.text('12 mm'), findsOneWidget);
      expect(find.textContaining('5.09 or later'), findsNothing);
      expect(onPressed(tester, find.byTooltip('Higher')), isNull);
      expect(onPressed(tester, find.byTooltip('Longer')), isNull);
      for (var i = 0; i < 4; i++) {
        await tester.tap(find.byTooltip('Lower'));
        await tester.pump();
      }
      for (var i = 0; i < 7; i++) {
        await tester.tap(find.byTooltip('Shorter'));
        await tester.pump();
      }
      expect(find.text('80%'), findsOneWidget);
      expect(find.text('5 mm'), findsOneWidget);
      await tester.tap(find.text('Apply'));
      await until(tester, find.text('Motor settings applied'));
      expect(flashWrites(), ['Z57FF9850', 'Z57FF9905']);
    });

    testWidgets('leaves blank limits blank, and resets set ones', (
      tester,
    ) async {
      firmware('NMMV05.09');
      machine.memory[0x57FF98] = 70;
      await openDialog(tester, showMotorDialog);
      expect(find.text('70%'), findsOneWidget);
      await tester.tap(find.text('Reset'));
      await tester.pump();
      expect(find.text('100%'), findsOneWidget);
      await tester.tap(find.text('Apply'));
      await until(tester, find.text('Motor settings applied'));
      expect(flashWrites(), ['Z57FF9570', 'Z57FF9403', 'Z57FF9864']);
    });

    testWidgets('does not touch the limits of older firmware', (tester) async {
      machine.memory[0x57FF98] = 70;
      await openDialog(tester, showMotorDialog);
      expect(find.text('100%'), findsOneWidget);
      expect(find.textContaining('5.09 or later'), findsOneWidget);
      expect(onPressed(tester, find.byTooltip('Lower')), isNull);
      expect(onPressed(tester, find.byTooltip('Shorter')), isNull);
      final session = container.read(machineSessionProvider.notifier);
      await tester.runAsync(() async {
        expect(await session.writeMachineSettings([(0x57FF98, 80)]), isFalse);
      });
      expect(flashWrites(), isEmpty);
    });

    testWidgets('says why the limits are gray where it is seen', (
      tester,
    ) async {
      await openDialog(tester, showMotorDialog);
      // The size the window opens with.
      tester.view.physicalSize = const Size(900, 692);
      await tester.pumpAndSettle();
      expect(
        find.textContaining('5.09 or later').hitTestable(),
        findsOneWidget,
      );
    });

    testWidgets('refuses limits the firmware would not take', (tester) async {
      firmware('NMMV05.09');
      await openDialog(tester, showMotorDialog);
      final session = container.read(machineSessionProvider.notifier);
      await tester.runAsync(() async {
        for (final w in [(0x57FF98, 29), (0x57FF98, 101), (0x57FF99, 13)]) {
          expect(await session.writeMachineSettings([w]), isFalse);
        }
      });
      expect(flashWrites(), isEmpty);
    });

    testWidgets('cannot be applied without a machine', (tester) async {
      await openDialog(tester, showMotorDialog, connect: false);
      expect(find.text('880'), findsOneWidget);
      expect(find.textContaining('Not connected'), findsOneWidget);
      expect(onPressed(tester, find.text('Apply')), isNull);
    });
  });

  group('general settings', () {
    testWidgets('reads the machine and writes only what was changed', (
      tester,
    ) async {
      await openDialog(tester, showGeneralSettingsDialog);
      expect(switchOf(tester, 'Feed dog high/low').value, isTrue);
      expect(countOf(tester, 'Feed dog high/low'), 2);
      expect(switchOf(tester, 'Stitch pattern').value, isFalse);
      expect(countOf(tester, 'Lower thread control'), 3);
      expect(switchOf(tester, 'Sewing light').value, isTrue);
      expect(switchOf(tester, 'Welcome screen').value, isTrue);

      await tester.tap(
        find.descendant(
          of: row('Stitch pattern'),
          matching: find.byType(Switch),
        ),
      );
      await tester.pump();
      await tester.tap(
        find.descendant(of: row('Stitch pattern'), matching: find.text('3')),
      );
      await tester.pump();
      await tester.tap(
        find.descendant(of: row('Sewing light'), matching: find.byType(Switch)),
      );
      await tester.pump();
      expect(switchOf(tester, 'Stitch pattern').value, isTrue);
      expect(countOf(tester, 'Stitch pattern'), 3);

      await tester.tap(find.text('Apply'));
      await until(tester, find.text('Settings applied'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(GeneralSettingsDialog), findsNothing);
      expect(flashWrites(), ['Z57EFC700', 'Z57EFCA01', 'Z57EFCB03']);
      expect(
        [for (var i = 0; i < basic.length; i++) machine.memory[0x57EFC6 + i]],
        [...basic]
          ..[1] = 0x00
          ..[4] = 0x01
          ..[5] = 0x03,
      );
    });

    testWidgets('cannot be changed or applied without a machine', (
      tester,
    ) async {
      await openDialog(tester, showGeneralSettingsDialog, connect: false);
      expect(switchOf(tester, 'Sewing light').onChanged, isNull);
      expect(onPressed(tester, find.text('Apply')), isNull);
      expect(onPressed(tester, find.text('Cancel')), isNotNull);
    });

    testWidgets('says so when the machine cannot be read', (tester) async {
      machine.failedReadAddresses.add(GeneralSettings.address);
      await openDialog(tester, showGeneralSettingsDialog, connect: false);
      await tester.runAsync(
        () => container.read(machineSessionProvider.notifier).connect('COM9'),
      );
      await until(
        tester,
        find.text('The setting could not be read from the machine.'),
      );
      expect(onPressed(tester, find.text('Apply')), isNull);
      expect(flashWrites(), isEmpty);
    });
  });

  group('hoop guard time', () {
    test('knows which firmware has it', () {
      expect(HoopGuard.supportedBy('NMMV05.06'), isFalse);
      expect(HoopGuard.supportedBy('NMMV05.07'), isTrue);
      expect(HoopGuard.supportedBy('NMMV05.12'), isTrue);
      expect(HoopGuard.supportedBy('NMMV06.00'), isTrue);
      expect(HoopGuard.supportedBy('NMMV03.01'), isFalse);
      expect(HoopGuard.supportedBy('SRMV05.07'), isFalse);
      expect(HoopGuard.fromByte(0xFF), 0);
      expect(HoopGuard.fromByte(51), 0);
      expect(HoopGuard.fromByte(50), 50);
      expect(HoopGuard.less(0), isNull);
      expect(HoopGuard.more(50), isNull);
    });

    testWidgets('starts at nought, goes no lower, and writes what was chosen', (
      tester,
    ) async {
      firmware('NMMV05.07');
      await openDialog(tester, showHoopGuardDialog);
      expect(find.text('+0 ms'), findsNWidgets(2));
      final shorter = find.byTooltip('Shorter');
      final longer = find.byTooltip('Longer');
      expect(onPressed(tester, shorter.first), isNull);
      expect(onPressed(tester, shorter.last), isNull);

      for (var i = 0; i < 3; i++) {
        await tester.tap(longer.first);
        await tester.pump();
      }
      await tester.tap(longer.last);
      await tester.pump();
      expect(find.text('+15 ms'), findsOneWidget);
      expect(find.text('+5 ms'), findsOneWidget);
      expect(onPressed(tester, shorter.first), isNotNull);

      await tester.tap(find.text('Apply'));
      await until(tester, find.text('Hoop guard times applied'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(HoopGuardDialog), findsNothing);
      expect(flashWrites(), ['Z57FF960F', 'Z57FF9705']);
    });

    testWidgets('stops at the most, and resets to nought', (tester) async {
      firmware('NMMV05.07');
      machine.memory
        ..[0x57FF96] = 45
        ..[0x57FF97] = 20;
      await openDialog(tester, showHoopGuardDialog);
      expect(find.text('+45 ms'), findsOneWidget);
      expect(find.text('+20 ms'), findsOneWidget);
      final longer = find.byTooltip('Longer').first;
      await tester.tap(longer);
      await tester.pump();
      expect(find.text('+50 ms'), findsOneWidget);
      expect(onPressed(tester, longer), isNull);

      await tester.tap(find.text('Reset'));
      await tester.pump();
      expect(find.text('+0 ms'), findsNWidgets(2));
      await tester.tap(find.text('Apply'));
      await until(tester, find.text('Hoop guard times applied'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(flashWrites(), ['Z57FF9600', 'Z57FF9700']);
    });

    testWidgets('needs the 5.07 firmware', (tester) async {
      await openDialog(tester, showHoopGuardDialog, connect: false);
      await tester.runAsync(
        () => container.read(machineSessionProvider.notifier).connect('COM9'),
      );
      await until(tester, find.textContaining('firmware 5.07 or later'));
      expect(onPressed(tester, find.text('Apply')), isNull);
      expect(machine.commandLog.where((c) => c.startsWith('R57FF9')), isEmpty);
      final session = container.read(machineSessionProvider.notifier);
      expect(
        await tester.runAsync(
          () => session.writeMachineSettings([(HoopGuard.beforeAddress, 10)]),
        ),
        isFalse,
      );
      expect(flashWrites(), isEmpty);
    });

    test('is not written past its most', () async {
      firmware('NMMV05.07');
      final session = container.read(machineSessionProvider.notifier);
      await session.connect('COM9');
      expect(
        await session.writeMachineSettings([(HoopGuard.afterAddress, 51)]),
        isFalse,
      );
      expect(flashWrites(), isEmpty);
      expect(
        await session.writeMachineSettings([(HoopGuard.afterAddress, 50)]),
        isTrue,
      );
      expect(flashWrites(), ['Z57FF9732']);
    });
  });

  testWidgets('all three are in the Machine Settings menu', (tester) async {
    await tester.pumpWidget(
      const ProviderScope(child: EmbroideryCommunicatorApp()),
    );
    await tester.pump();
    for (final (item, title) in [
      ('Motor', 'Motor Speed'),
      ('General', 'General Settings'),
      ('Hoop Guard Time', 'Hoop Guard Time'),
    ]) {
      await tester.tap(find.widgetWithText(SubmenuButton, 'Machine Settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(MenuItemButton, item));
      await tester.pumpAndSettle();
      expect(find.text(title), findsWidgets);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('only the settings may be written', () async {
    final session = container.read(machineSessionProvider.notifier);
    await session.connect('COM9');
    for (final address in [0x57FF80, 0x57EFC8, 0x57EFC9, 0x57FF8A, 0x57FFA0]) {
      expect(await session.writeMachineSettings([(address, 0)]), isFalse);
    }
    expect(flashWrites(), isEmpty);
    expect(await session.writeMachineSettings([(0x57EFC6, 0)]), isTrue);
    expect(flashWrites(), ['Z57EFC600']);
  });
}
