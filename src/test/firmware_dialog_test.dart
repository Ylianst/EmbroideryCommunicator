import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:embroidery_communicator/domain/models/enums.dart';
import 'package:embroidery_communicator/domain/models/firmware_image.dart';
import 'package:embroidery_communicator/l10n/app_localizations.dart';
import 'package:embroidery_communicator/protocol/machine_controller.dart';
import 'package:embroidery_communicator/protocol/protocol_timing.dart';
import 'package:embroidery_communicator/state/session.dart';
import 'package:embroidery_communicator/ui/firmware_dialog.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_machine.dart';
import 'support/firmware_fixture.dart';

void main() {
  late FakeMachine machine;
  late ProviderContainer container;
  late Uint8List selectedFile;
  late String selectedFilename;
  late Directory downloadDirectory;
  FileSaveLocation? saveLocation;
  Completer<FileSaveLocation?>? pendingSaveLocation;

  setUp(() async {
    machine = FakeMachine();
    selectedFile = firmwareFixture();
    selectedFilename = 'test.BE';
    downloadDirectory = await Directory.systemTemp.createTemp(
      'firmware-download-test-',
    );
    saveLocation = null;
    pendingSaveLocation = null;
    final image = FirmwareImage.decode(firmwareFixture());
    final padded = image.banks.single.paddedData();
    for (var i = 0; i < padded.length; i++) {
      machine.memory[0x200000 + i] = padded[i];
    }
    machine.memory[0x57FF80] = 0xB4;
    machine.memory[0x57FF81] = 0xA5;
    container = ProviderContainer(
      overrides: [
        transportFactoryProvider.overrideWithValue(
          (port, {int baudRate = 19200}) => machine,
        ),
        protocolTimingProvider.overrideWithValue(ProtocolTiming.fast),
        controllerTimingProvider.overrideWithValue(ControllerTiming.fast),
        firmwareFilePickerProvider.overrideWithValue(
          () async => XFile.fromData(
            selectedFile,
            path: selectedFilename,
            name: selectedFilename,
          ),
        ),
        firmwareSaveLocationProvider.overrideWithValue(
          (_) async =>
              pendingSaveLocation?.future ?? Future.value(saveLocation),
        ),
      ],
    );
    await container.read(machineSessionProvider.notifier).connect('COM-TEST');
  });

  tearDown(() async {
    container.dispose();
    await downloadDirectory.delete(recursive: true);
  });

  Future<void> openDialog(WidgetTester tester, {bool chooseFile = true}) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showFirmwareDialog(context),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('Download'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'OK'))
          .onPressed,
      isNull,
    );
    if (chooseFile) {
      await tester.tap(find.text('Select .BE or .zip file'));
      if (selectedFilename.endsWith('.zip')) {
        await tester.pump();
        await tester.runAsync(() async {
          await Future.doWhile(() async {
            await Future<void>.delayed(const Duration(milliseconds: 10));
            await tester.pump();
            return find.text('Loading...').evaluate().isNotEmpty;
          }).timeout(const Duration(seconds: 10));
        });
      }
      await tester.pumpAndSettle();
    }
  }

  testWidgets('ZIP verification automatically reports the matching entry', (
    tester,
  ) async {
    selectedFile = firmwarePackageFixture();
    selectedFilename = 'firmware.zip';
    await openDialog(tester);
    expect(find.textContaining('automatically match all 2'), findsOneWidget);
    expect(find.text('Artista 165 / 170 / 180'), findsOneWidget);
    expect(find.text('Artista 185'), findsOneWidget);
    await tester.runAsync(() async {
      final completed = Completer<void>();
      final subscription = container.listen(machineSessionProvider, (
        previous,
        next,
      ) {
        if (previous?.busy == true && !next.busy && !completed.isCompleted) {
          completed.complete();
        }
      });
      try {
        await tester.tap(find.text('OK'));
        await completed.future.timeout(const Duration(seconds: 10));
      } finally {
        subscription.close();
      }
    });
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Found: Artista 165 / 170 / 180'),
      findsOneWidget,
    );
    expect(machine.commandLog.any((c) => c.startsWith('PB')), isFalse);
  });

  testWidgets(
    'ZIP upload requires selection and programs the confirmed entry',
    (tester) async {
      selectedFile = firmwarePackageFixture();
      selectedFilename = 'firmware.zip';
      await openDialog(tester);
      await tester.tap(find.text('Upload'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'OK'))
            .onPressed,
        isNull,
      );
      await tester.ensureVisible(find.text('Artista 185'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Artista 185'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Upload Artista 185 - NMMV04.04 - English'),
        findsOneWidget,
      );
      await tester.runAsync(() async {
        final completed = Completer<void>();
        final subscription = container.listen(machineSessionProvider, (
          previous,
          next,
        ) {
          if (previous?.busy == true && !next.busy && !completed.isCompleted) {
            completed.complete();
          }
        });
        try {
          await tester.tap(find.widgetWithText(FilledButton, 'Upload'));
          await Future.doWhile(() async {
            await tester.pump(const Duration(milliseconds: 20));
            await Future<void>.delayed(const Duration(milliseconds: 10));
            return !completed.isCompleted;
          }).timeout(const Duration(seconds: 10));
        } finally {
          subscription.close();
        }
      });
      await tester.pumpAndSettle();
      expect(machine.commandLog, containsAllInOrder(['H', 'PB20']));
      expect(machine.memory[0x200000], 1);
      expect(container.read(machineSessionProvider).isConnected, isFalse);
      expect(
        find.textContaining('Power-cycle the sewing machine'),
        findsWidgets,
      );
    },
  );

  testWidgets('selects file and verifies to completion with progress', (
    tester,
  ) async {
    await openDialog(tester);
    expect(find.text('test.BE'), findsOneWidget);
    await tester.runAsync(() async {
      final completed = Completer<void>();
      final subscription = container.listen(machineSessionProvider, (
        previous,
        next,
      ) {
        if (previous?.busy == true && !next.busy && !completed.isCompleted) {
          completed.complete();
        }
      });
      try {
        await tester.tap(find.text('OK'));
        await completed.future.timeout(const Duration(seconds: 10));
      } finally {
        subscription.close();
      }
    });
    await tester.pumpAndSettle();
    expect(find.text('Firmware verification passed'), findsOneWidget);
    expect(find.textContaining('100.0%'), findsOneWidget);
    expect(machine.commandLog.any((c) => c.startsWith('PB')), isFalse);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(find.byType(FirmwareDialog), findsNothing);
  });

  testWidgets(
    'upload confirmation can be declined without halting or writing',
    (tester) async {
      await openDialog(tester);
      await tester.tap(find.text('Upload'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(find.text('Upload firmware?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(machine.commandLog, isNot(contains('H')));
      expect(machine.commandLog.any((c) => c.startsWith('PB')), isFalse);
      expect(container.read(machineSessionProvider).isConnected, isTrue);
    },
  );

  testWidgets(
    'download needs no input file and saves a complete .BE snapshot',
    (tester) async {
      final output = File('${downloadDirectory.path}\\download.BE');
      saveLocation = FileSaveLocation(output.path);
      machine.memory[0x204000] = 0x12;
      machine.memory[0x580123] = 0x34;
      await openDialog(tester, chooseFile: false);
      await tester.tap(find.text('Download'));
      await tester.pumpAndSettle();
      expect(find.text('Select .BE or .zip file'), findsNothing);
      expect(find.textContaining('48 banks'), findsOneWidget);
      await tester.runAsync(() async {
        await tester.tap(find.text('OK'));
        await Future.doWhile(() async {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump();
          // The file is complete a little before the dialog hears of it.
          return find.textContaining('Saved firmware snapshot').evaluate().isEmpty;
        }).timeout(const Duration(seconds: 30));
      });
      await tester.pumpAndSettle();
      final snapshot = FirmwareImage.decode(output.readAsBytesSync());
      expect(snapshot.isSnapshot, isTrue);
      expect(snapshot.banks.length, 48);
      expect(snapshot.banks.first.payload[0x4000], 0x12);
      expect(
        snapshot.banks.firstWhere((bank) => bank.number == 0x58).payload[0x123],
        0x34,
      );
      expect(find.textContaining('Saved firmware snapshot'), findsOneWidget);
      expect(find.textContaining('100.0%'), findsOneWidget);
      expect(container.read(machineSessionProvider).isConnected, isTrue);
      expect(container.read(machineSessionProvider).busy, isFalse);
      expect(machine.commandLog, isNot(contains('H')));
    },
  );

  testWidgets('cancelling output picker does not start a download', (
    tester,
  ) async {
    await openDialog(tester, chooseFile: false);
    await tester.tap(find.text('Download'));
    await tester.pumpAndSettle();
    machine.commandLog.clear();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(machine.commandLog, isEmpty);
    expect(downloadDirectory.listSync(), isEmpty);
    expect(container.read(machineSessionProvider).busy, isFalse);
  });

  testWidgets('an unanswered output picker still leaves the dialog closable', (
    tester,
  ) async {
    // A sandboxed macOS build with no file-access entitlement gets no panel
    // and no callback, so the picker's future never completes. The dialog has
    // to survive that rather than strand the user with every control dead.
    pendingSaveLocation = Completer<FileSaveLocation?>();
    await openDialog(tester, chooseFile: false);
    await tester.tap(find.text('Download'));
    await tester.pumpAndSettle();
    machine.commandLog.clear();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, 'Close'))
          .onPressed,
      isNotNull,
    );
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(find.text('Firmware'), findsNothing);
    expect(machine.commandLog, isEmpty);
  });

  testWidgets('failed raw download leaves the selected output untouched', (
    tester,
  ) async {
    final output = File('${downloadDirectory.path}\\existing.BE');
    output.writeAsBytesSync([1, 2, 3]);
    saveLocation = FileSaveLocation(output.path);
    machine.largeReadByteLimit = 145;
    await openDialog(tester, chooseFile: false);
    await tester.tap(find.text('Download'));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      final completed = Completer<void>();
      final subscription = container.listen(machineSessionProvider, (
        previous,
        next,
      ) {
        if (previous?.busy == true && !next.busy && !completed.isCompleted) {
          completed.complete();
        }
      });
      try {
        await tester.tap(find.text('OK'));
        await completed.future.timeout(const Duration(seconds: 10));
      } finally {
        subscription.close();
      }
    });
    await tester.pumpAndSettle();
    expect(output.readAsBytesSync(), [1, 2, 3]);
    expect(
      find.textContaining('Firmware read failed at 0x200000'),
      findsOneWidget,
    );
    expect(find.textContaining('Saved firmware snapshot'), findsNothing);
  });

  testWidgets('loaded full-bank snapshot warns before upload', (tester) async {
    final payloads = [for (var i = 0; i < 48; i++) Uint8List(65536)];
    payloads.first.setAll(
      0,
      FirmwareImage.decode(firmwareFixture()).banks.single.payload,
    );
    selectedFile = FirmwareImage.snapshot(
      target: SessionMode.sewingMachine,
      payloads: payloads,
    ).encode();
    await openDialog(tester);
    expect(
      find.textContaining('WARNING: Full candidate-bank snapshot'),
      findsOneWidget,
    );
    await tester.tap(find.text('Upload'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('WARNING: This is a full candidate-bank snapshot'),
      findsOneWidget,
    );
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(machine.commandLog, isNot(contains('H')));
  });
}
