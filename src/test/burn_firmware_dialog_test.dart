import 'dart:async';
import 'dart:typed_data';
import 'dart:ui';

import 'package:embroidery_communicator/l10n/app_localizations.dart';
import 'package:embroidery_communicator/protocol/application_burner.dart';
import 'package:embroidery_communicator/protocol/machine_controller.dart';
import 'package:embroidery_communicator/protocol/protocol_timing.dart';
import 'package:embroidery_communicator/services/application_firmware.dart';
import 'package:embroidery_communicator/state/port_providers.dart';
import 'package:embroidery_communicator/state/session.dart';
import 'package:embroidery_communicator/ui/burn_firmware_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_boot_rom.dart';
import 'support/fake_machine.dart';

void main() {
  late FakeMachine machine;
  late FakeBootRom rom;
  late ProviderContainer container;
  late List<String> opened;
  late List<ApplicationFirmware> downloads;
  Object? downloadError;
  final image = Uint8List(ApplicationBurner.length)
    ..fillRange(0, ApplicationBurner.length, 0x5A)
    ..setAll(0x100, 'NMMV05.05'.codeUnits);

  void setVersion(String version) {
    machine.memory.addAll({
      for (final (i, c) in '$version\x00English\x00'.codeUnits.indexed)
        0x200100 + i: c,
      0x57FF80: 0xB4,
      0x57FF81: 0xA5,
    });
    rom.install(version);
  }

  setUp(() {
    machine = FakeMachine();
    rom = FakeBootRom();
    opened = [];
    downloads = [];
    downloadError = null;
    setVersion('NMMV03.01');
    container = ProviderContainer(
      overrides: [
        // The running machine first, and its boot ROM once it has let go.
        transportFactoryProvider.overrideWithValue((port, {baudRate = 19200}) {
          opened.add('$port $baudRate');
          if (machine.commandLog.isEmpty) return machine;
          unawaited(
            Future.delayed(const Duration(milliseconds: 50), rom.powerCycle),
          );
          return rom;
        }),
        protocolTimingProvider.overrideWithValue(ProtocolTiming.fast),
        controllerTimingProvider.overrideWithValue(ControllerTiming.fast),
        applicationFirmwareProvider.overrideWith(
          (ref, firmware) => ({onProgress, cancelled}) async {
            downloads.add(firmware);
            if (downloadError case final error?) throw error;
            onProgress?.call(1, 2);
            return image;
          },
        ),
      ],
    );
  });
  tearDown(() => container.dispose());

  Future<void> openDialog(
    WidgetTester tester, {
    bool connect = true,
    ApplicationFirmware firmware = ApplicationFirmware.v505,
  }) async {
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
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => showBurnFirmwareDialog(context, firmware),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  /// Taps [button] and waits for [until] to be on screen.
  Future<void> press(WidgetTester tester, String button, String until) async {
    await tester.runAsync(() async {
      await tester.tap(find.text(button));
      for (var i = 0; i < 1000; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump(const Duration(milliseconds: 10));
        if (find.textContaining(until).evaluate().isNotEmpty) return;
      }
      final shown = tester
          .widgetList<Text>(find.byType(Text))
          .map((text) => text.data);
      fail('"$until" never appeared, but $shown');
    });
  }

  testWidgets('asks first, and Cancel does nothing', (tester) async {
    await openDialog(tester);
    expect(find.textContaining('must have the V3 firmware'), findsOneWidget);
    expect(find.textContaining('xystitch protocol'), findsOneWidget);
    expect(find.text('Proceed'), findsOneWidget);
    final before = machine.commandLog.length;
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.byType(BurnFirmwareDialog), findsNothing);
    expect(machine.commandLog.length, before);
    expect(downloads, isEmpty);
    expect(container.read(machineSessionProvider).isConnected, isTrue);
  });

  testWidgets('burns a V3 machine', (tester) async {
    final hold = Completer<void>();
    rom.hold = hold.future;
    await openDialog(tester);
    await press(tester, 'Proceed', 'Writing the firmware');
    final bar = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(bar.value, isNotNull);
    expect(find.textContaining('Do not switch the machine off'), findsOne);
    expect(
      tester.widget<TextButton>(find.widgetWithText(TextButton, 'Cancel')),
      isA<TextButton>().having((b) => b.onPressed, 'onPressed', isNull),
    );
    expect(
      await tester.binding.handleRequestAppExit(),
      AppExitResponse.cancel,
    );
    rom.hold = null;
    hold.complete();
    await press(tester, 'Cancel', 'installed and verified');
    expect(rom.application, image);
    expect(rom.log.last, 'X');
    expect(downloads, [ApplicationFirmware.v505]);
    expect(opened.last, 'COM9 19200');
    final session = container.read(machineSessionProvider);
    expect((session.isConnected, session.busy), (false, false));
    expect(
      await tester.binding.handleRequestAppExit(),
      AppExitResponse.exit,
    );
    await tester.tap(find.text('Dismiss'));
    await tester.pumpAndSettle();
    expect(find.byType(BurnFirmwareDialog), findsNothing);
  });

  testWidgets('turns down other firmware and leaves the machine alone', (
    tester,
  ) async {
    setVersion('NMMV02.08');
    await openDialog(tester);
    await press(tester, 'Proceed', 'must be upgraded to V3 firmware');
    expect(find.textContaining('not compatible with this v5.05'), findsOne);
    expect(find.textContaining('NMMV02.08'), findsOneWidget);
    expect(find.text('Dismiss'), findsOneWidget);
    expect(find.text('Try again'), findsNothing);
    expect(downloads, isEmpty);
    expect(opened.length, 1);
    final session = container.read(machineSessionProvider);
    expect((session.isConnected, session.busy), (true, false));
  });

  testWidgets('installs the version that was chosen', (tester) async {
    await openDialog(tester, firmware: ApplicationFirmware.v504);
    expect(find.text('Burn v5.04 Application Firmware'), findsOneWidget);
    await press(tester, 'Proceed', 'v5.04 firmware has been installed');
    expect(downloads, [ApplicationFirmware.v504]);
  });

  testWidgets('installs 5.12', (tester) async {
    await openDialog(tester, firmware: ApplicationFirmware.v512);
    expect(find.text('Burn v5.12 Application Firmware'), findsOneWidget);
    await press(tester, 'Proceed', 'v5.12 firmware has been installed');
    expect(downloads, [ApplicationFirmware.v512]);
  });

  testWidgets('installs 5.11', (tester) async {
    await openDialog(tester, firmware: ApplicationFirmware.v511);
    expect(find.text('Burn v5.11 Application Firmware'), findsOneWidget);
    await press(tester, 'Proceed', 'v5.11 firmware has been installed');
    expect(downloads, [ApplicationFirmware.v511]);
  });

  testWidgets('installs 5.10', (tester) async {
    await openDialog(tester, firmware: ApplicationFirmware.v510);
    expect(find.text('Burn v5.10 Application Firmware'), findsOneWidget);
    await press(tester, 'Proceed', 'v5.10 firmware has been installed');
    expect(downloads, [ApplicationFirmware.v510]);
  });

  testWidgets('installs 5.09', (tester) async {
    await openDialog(tester, firmware: ApplicationFirmware.v509);
    expect(find.text('Burn v5.09 Application Firmware'), findsOneWidget);
    await press(tester, 'Proceed', 'v5.09 firmware has been installed');
    expect(downloads, [ApplicationFirmware.v509]);
  });

  testWidgets('installs 5.07', (tester) async {
    await openDialog(tester, firmware: ApplicationFirmware.v507);
    expect(find.text('Burn v5.07 Application Firmware'), findsOneWidget);
    await press(tester, 'Proceed', 'v5.07 firmware has been installed');
    expect(downloads, [ApplicationFirmware.v507]);
  });

  testWidgets('installs 5.06', (tester) async {
    await openDialog(tester, firmware: ApplicationFirmware.v506);
    expect(find.text('Burn v5.06 Application Firmware'), findsOneWidget);
    await press(tester, 'Proceed', 'v5.06 firmware has been installed');
    expect(downloads, [ApplicationFirmware.v506]);
  });

  testWidgets('goes back to 3.01, and says what that takes away', (
    tester,
  ) async {
    setVersion('NMMV05.09');
    await openDialog(tester, firmware: ApplicationFirmware.v301);
    expect(find.text('Burn v3.01 Application Firmware'), findsOneWidget);
    expect(find.textContaining("Bernina's own v3.01"), findsOneWidget);
    expect(find.textContaining('xystitch'), findsNothing);
    await press(tester, 'Proceed', 'v3.01 firmware has been installed');
    expect(downloads, [ApplicationFirmware.v301]);
  });

  testWidgets('does not put 3.01 on older firmware', (tester) async {
    setVersion('NMMV02.08');
    await openDialog(tester, firmware: ApplicationFirmware.v301);
    await press(tester, 'Proceed', 'only from V3 or V5');
    expect(find.textContaining('NMMV02.08'), findsOneWidget);
    expect(find.textContaining('must be upgraded'), findsNothing);
    expect(find.text('Try again'), findsNothing);
    expect(downloads, isEmpty);
  });

  testWidgets('a failed download touches nothing and can be tried again', (
    tester,
  ) async {
    downloadError = const BurnException(BurnFailure.download, 'HTTP 404');
    await openDialog(tester);
    await press(tester, 'Proceed', 'could not be downloaded');
    expect(find.text('HTTP 404'), findsOneWidget);
    expect(find.text('Nothing was written to the machine.'), findsOneWidget);
    expect(container.read(machineSessionProvider).isConnected, isTrue);
    downloadError = null;
    await press(tester, 'Try again', 'installed and verified');
    expect(rom.application, image);
  });

  testWidgets('a burn that breaks off can be finished', (tester) async {
    rom.badPage = 0x200000;
    await openDialog(tester);
    await press(tester, 'Proceed', 'firmware in the machine is incomplete');
    expect(find.text('Nothing was written to the machine.'), findsNothing);
    // Broken off with the version gone.
    rom
      ..badPage = null
      ..erase();
    await press(tester, 'Try again', 'installed and verified');
    expect(rom.application, image);
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('works on a machine that cannot be connected to', (tester) async {
    machine.commandLog.add('-');
    await openDialog(tester, connect: false);
    await press(tester, 'Proceed', 'No serial port has been chosen');
    container.read(selectedPortProvider.notifier).select('COM7');
    await press(tester, 'Try again', 'installed and verified');
    expect(opened, ['COM7 19200']);
    expect(rom.application, image);
  });
}
