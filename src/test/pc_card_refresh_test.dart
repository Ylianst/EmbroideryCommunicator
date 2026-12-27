import 'dart:io';
import 'dart:typed_data';

import 'package:embroidery_communicator/app.dart';
import 'package:embroidery_communicator/domain/models/embroidery_file.dart';
import 'package:embroidery_communicator/domain/models/enums.dart' as machine;
import 'package:embroidery_communicator/domain/models/firmware_info.dart';
import 'package:embroidery_communicator/protocol/machine_controller.dart';
import 'package:embroidery_communicator/protocol/protocol_timing.dart';
import 'package:embroidery_communicator/state/session.dart';
import 'package:embroidery_communicator/ui/save_exp_file.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_machine.dart';

/// A machine with a module whose PC card can be changed at any time. As on the
/// real one, what is on it is only seen once the module is told to look.
class _CardMachine {
  final fake = FakeMachine();

  /// The names on the card that is in the slot; null when the slot is empty.
  List<String>? card;

  /// The names in the module's own memory.
  List<String> own = ['Own'];

  bool _cardSelected = false;

  _CardMachine() {
    _session(module: false);
    _text(0x200100, 'NMMV03.01');
    fake.onCommand = (command) {
      if (command == 'TrMEYQ') _session(module: true);
      if (command == 'TrME') _session(module: false);
    };
    fake.functionStatus = (function) {
      if (function == 0x00A1) _cardSelected = false;
      if (function == 0x0051) _cardSelected = true;
      if (function == 0x0021) _list(_cardSelected ? card ?? [] : own);
      return null;
    };
  }

  void insert(List<String>? names) {
    card = names;
    fake.memory[0xFFFED9] = names == null ? 0x82 : 0x83;
  }

  void _session({required bool module}) {
    fake.memory[0x57FF80] = module ? 0x00 : 0xB4;
    fake.memory[0x57FF81] = module ? 0x00 : 0xA5;
  }

  void _list(List<String> names) {
    fake.memory[0x024080] = names.length;
    for (var i = 0; i < names.length; i++) {
      for (var j = 0; j < 32; j++) {
        fake.memory[0x0240D5 + i * 32 + j] = 0;
      }
      _text(0x0240D5 + i * 32, names[i]);
    }
  }

  void _text(int address, String text) {
    for (var i = 0; i < text.length; i++) {
      fake.memory[address + i] = text.codeUnitAt(i);
    }
  }
}

class _CardSession extends MachineSessionNotifier {
  int refreshes = 0;
  bool succeeds = true;

  @override
  MachineSessionState build() => MachineSessionState(
    status: machine.ConnectionState.connected,
    module: FirmwareInfo(
      mode: machine.SessionMode.embroideryModule,
      pcCardInserted: true,
    ),
    pcCardFiles: [EmbroideryFile(fileId: 0, fileName: 'Rose')],
  );

  void publish(MachineSessionState value) => state = value;

  int downloads = 0;
  Uint8List? data = Uint8List.fromList([1, 2]);

  @override
  Future<EmbroideryFile?> download(
    machine.StorageLocation location,
    EmbroideryFile file,
  ) async {
    downloads++;
    if (data == null) {
      downloadError = 'directory: Command timeout';
      return null;
    }
    return EmbroideryFile(fileId: file.fileId, fileData: data);
  }

  int storedDownloads = 0;
  Uint8List? storedData = Uint8List.fromList([0, 0x80, 0x81]);

  @override
  Future<Uint8List?> downloadStored(
    machine.StorageLocation location,
    EmbroideryFile file,
  ) async {
    storedDownloads++;
    if (storedData == null) downloadError = 'storage header: Command timeout';
    return storedData;
  }

  @override
  Future<bool> refreshPcCard() async {
    refreshes++;
    return succeeds;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('refreshPcCard', () {
    late _CardMachine device;
    late ProviderContainer container;
    late MachineSessionNotifier notifier;

    MachineSessionState state() => container.read(machineSessionProvider);
    List<String> names() => [for (final f in state().pcCardFiles) f.fileName];

    Future<void> connect(List<String>? card) async {
      device = _CardMachine()..insert(card);
      container = ProviderContainer(
        overrides: [
          transportFactoryProvider.overrideWithValue(
            (port, {int baudRate = 19200}) => device.fake,
          ),
          protocolTimingProvider.overrideWithValue(ProtocolTiming.fast),
          controllerTimingProvider.overrideWithValue(ControllerTiming.fast),
        ],
      );
      addTearDown(container.dispose);
      notifier = container.read(machineSessionProvider.notifier);
      await notifier.connect('COM-TEST');
    }

    test('lists the card that is in now, and only the card', () async {
      await connect(['Rose', 'Tulip', 'Daisy']);
      expect(names(), ['Rose', 'Tulip', 'Daisy']);
      final own = state().moduleFiles;
      expect(own.single.fileName, 'Own');

      device.insert(['Dragon']);
      expect(names(), hasLength(3), reason: 'nothing says the card changed');

      device.fake.functionLog.clear();
      expect(await notifier.refreshPcCard(), isTrue);
      expect(names(), ['Dragon']);
      expect(state().moduleFiles, same(own));
      expect(device.fake.functionLog, contains(0x0051));
      expect(device.fake.functionLog, isNot(contains(0x00A1)));
      expect(state().busy, isFalse);
      expect(state().message, 'Ready');
      // Left as a full refresh leaves it: out of the module's session.
      expect(device.fake.rawSent.toString(), endsWith('TrME'));
    });

    test(
      'an empty slot empties the list, and the next card fills it',
      () async {
        await connect(['Rose']);
        device.insert(null);
        expect(await notifier.refreshPcCard(), isTrue);
        expect(names(), isEmpty);
        expect(state().module!.pcCardInserted, isFalse);
        expect(state().module!.version, 'NMMV03.01');

        device.insert(['Dragon']);
        expect(await notifier.refreshPcCard(), isTrue);
        expect(names(), ['Dragon']);
        expect(state().module!.pcCardInserted, isTrue);
      },
    );

    test('a card put in after connecting is found', () async {
      await connect(null);
      expect(names(), isEmpty);
      expect(state().module!.pcCardInserted, isFalse);

      device.insert(['Rose']);
      expect(await notifier.refreshPcCard(), isTrue);
      expect(names(), ['Rose']);
      expect(state().module!.pcCardInserted, isTrue);
    });

    test('a card that cannot be read is reported', () async {
      await connect(['Rose']);
      final status = device.fake.functionStatus!;
      device.fake.functionStatus = (function) {
        status(function);
        return function == 0x0021 ? 0x1004 : null;
      };
      expect(await notifier.refreshPcCard(), isFalse);
      expect(names(), isEmpty);
      expect(state().busy, isFalse);
      expect(state().isConnected, isTrue);

      // And a machine that does not say whether there is one.
      device.fake.failedReadAddresses.add(0xFFFED9);
      expect(await notifier.refreshPcCard(), isFalse);
      expect(state().module!.pcCardInserted, isTrue);
      expect(state().busy, isFalse);
    });

    test('a disconnection part way through stays disconnected', () async {
      await connect(['Rose', 'Tulip']);
      final refresh = notifier.refreshPcCard();
      await notifier.disconnect();
      expect(await refresh, isTrue);
      expect(state().isConnected, isFalse);
      expect(state().message, 'Disconnected');
      expect(state().busy, isFalse);
      expect(names(), isEmpty);
    });

    test('does nothing while the machine is busy', () async {
      await connect(['Rose']);
      final first = notifier.refreshPcCard();
      expect(state().busy, isTrue);
      expect(await notifier.refreshPcCard(), isFalse);
      expect(await first, isTrue);
      expect(names(), ['Rose']);
    });

    test('a file asked for before the list is complete is refused', () async {
      await connect(['Rose', 'Tulip', 'Daisy']);
      const card = machine.StorageLocation.pcCard;
      final asked = <Object?>[];
      final after = <(bool, String?)>[];
      // As soon as the first name is up, which is when it can be chosen.
      container.listen(machineSessionProvider.select((s) => s.pcCardFiles), (
        _,
        files,
      ) {
        if (files.isEmpty || asked.isNotEmpty) return;
        asked.add(notifier.download(card, files.first));
        asked.add(notifier.delete(card, files.first));
        after.add((state().busy, state().message));
      });
      final refresh = notifier.refreshPcCard();

      expect(await refresh, isTrue);
      expect(state().busy, isFalse);
      expect(names(), ['Rose', 'Tulip', 'Daisy']);
      // Refused, with the listing still shown to be running.
      expect(await (asked[0]! as Future<EmbroideryFile?>), isNull);
      expect(await (asked[1]! as Future<bool>), isFalse);
      expect(after, [(true, 'Reading machine…')]);
    });

    test('the module is asked nothing before a protocol reset', () async {
      await connect(['Rose']);
      device.fake.moduleNeedsReset = true;
      for (final address in [0x028F40, 0x028F48]) {
        for (var i = 0; i < 8; i++) {
          device.fake.memory[address + i] = 0;
        }
      }
      device.fake.memory[0x028F43] = 4; // four bytes of stitches
      final file = await notifier.download(
        machine.StorageLocation.pcCard,
        state().pcCardFiles.first,
      );
      expect(notifier.downloadError, isNull);
      expect(file?.fileData, hasLength(4));
      expect(await notifier.refreshPcCard(), isTrue);
    });

    test('a download that fails says at which step', () async {
      await connect(['Rose']);
      const card = machine.StorageLocation.pcCard;
      final file = state().pcCardFiles.first;
      final status = device.fake.functionStatus!;
      device.fake.functionStatus = (function) {
        status(function);
        return function == 0x0401 ? 0x1004 : null;
      };
      expect(await notifier.download(card, file), isNull);
      expect(
        notifier.downloadError,
        'loading the design: Function 0x401 failed, got 0x1004',
      );
      expect(state().busy, isFalse);

      device.insert(null);
      expect(await notifier.download(card, file), isNull);
      expect(notifier.downloadError, 'the module reports no card (0x82)');

      device.insert(['Rose']);
      device.fake.failedReadAddresses.add(0xFFFED9);
      expect(await notifier.download(card, file), isNull);
      expect(
        notifier.downloadError,
        startsWith('the card check got no answer: '),
      );

      // The cable pulled out: the port throws instead of answering.
      await device.fake.close();
      expect(await notifier.download(card, file), isNull);
      expect(notifier.downloadError, isNotNull);
      expect(state().busy, isFalse);
    });
  });

  group('file menu', () {
    late _CardSession session;
    final saved = <String>[];
    String? path;

    Future<void> openMenu(
      WidgetTester tester, {
      bool busy = false,
      bool tiles = false,
      bool alphabet = false,
    }) async {
      path = null;
      session = _CardSession();
      saved.clear();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            machineSessionProvider.overrideWith(() => session),
            expSaveLocationProvider.overrideWithValue((name) async {
              saved.add(name);
              return path == null ? null : FileSaveLocation(path!);
            }),
          ],
          child: const EmbroideryCommunicatorApp(),
        ),
      );
      await tester.pump();
      await tester.tap(find.widgetWithText(Tab, 'PC Card'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      if (tiles) {
        await tester.tap(find.byIcon(Icons.grid_view));
        await tester.pump();
      }
      session.publish(
        session.state.copyWith(
          busy: busy,
          pcCardFiles: [
            EmbroideryFile(
              fileName: 'Rose',
              fileAttributes: alphabet ? 0xAC : 0xA4,
            ),
          ],
        ),
      );
      await tester.pump();
      await tester.tap(find.text('Rose'), buttons: kSecondaryButton);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    Future<void> choose(WidgetTester tester, String item) async {
      await tester.tap(find.text(item), warnIfMissed: false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    testWidgets('downloads a design', (tester) async {
      await openMenu(tester);
      await choose(tester, 'Download…');
      expect(session.downloads, 1);
      expect(saved, ['Rose.exp']);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    for (final tiles in [false, true]) {
      testWidgets('is off while the machine is busy, '
          '${tiles ? 'tiles' : 'list'}', (tester) async {
        await openMenu(tester, busy: true, tiles: tiles);
        final items = tester.widgetList<PopupMenuItem<Object?>>(
          find.byWidgetPredicate((w) => w is PopupMenuItem),
        );
        expect(items, hasLength(3));
        expect(items.every((item) => !item.enabled), isTrue);
        await choose(tester, 'Download…');
        expect(session.downloads, 0);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }

    testWidgets('says why if the machine got busy while it was open', (
      tester,
    ) async {
      await openMenu(tester);
      session.publish(session.state.copyWith(busy: true));
      await choose(tester, 'Download…');
      expect(session.downloads, 0);
      expect(
        find.text('Another machine operation is in progress'),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('says why a download failed', (tester) async {
      await openMenu(tester);
      session.data = null;
      await choose(tester, 'Download…');
      expect(
        find.text('Download failed: directory: Command timeout'),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('saves an alphabet as it is stored', (tester) async {
      await openMenu(tester, alphabet: true);
      final folder = Directory.systemTemp.createTempSync('alphabet');
      addTearDown(() => folder.deleteSync(recursive: true));
      path = '${folder.path}/Rose.bin';
      await tester.runAsync(() async {
        await tester.tap(find.text('Download…'), warnIfMissed: false);
        await tester.pump();
        final said = find.text('Saved Rose.bin');
        for (var i = 0; i < 100 && said.evaluate().isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump(const Duration(milliseconds: 50));
        }
      });
      expect(session.downloads, 0);
      expect(session.storedDownloads, 1);
      expect(saved, ['Rose.bin']);
      // Every byte: what ends a design is not taken off here.
      expect(File(path!).readAsBytesSync(), [0, 0x80, 0x81]);
      expect(find.text('Saved Rose.bin'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('saves what has no stitches as it is stored', (tester) async {
      await openMenu(tester);
      session.data = Uint8List(0);
      await choose(tester, 'Download…');
      expect(session.downloads, 1);
      expect(session.storedDownloads, 1);
      expect(saved, ['Rose.bin']);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('says why an alphabet could not be read', (tester) async {
      await openMenu(tester, alphabet: true);
      session.storedData = null;
      await choose(tester, 'Download…');
      expect(saved, isEmpty);
      expect(
        find.text('Download failed: storage header: Command timeout'),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('refresh button', () {
    late _CardSession session;
    final button = find.widgetWithIcon(IconButton, Icons.refresh);

    Future<void> openTab(WidgetTester tester, String tab) async {
      await tester.tap(find.widgetWithText(Tab, tab));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    Future<void> start(WidgetTester tester) async {
      session = _CardSession();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [machineSessionProvider.overrideWith(() => session)],
          child: const EmbroideryCommunicatorApp(),
        ),
      );
      await tester.pump();
    }

    testWidgets('is beside the title of the PC Card tab alone', (tester) async {
      await start(tester);
      await openTab(tester, 'Embroidery');
      expect(button, findsNothing);
      await openTab(tester, 'PC Card');
      final title = tester.getRect(find.text('PC Card (1)'));
      final icon = tester.getRect(button);
      expect(icon.left - title.right, inInclusiveRange(0, 16));
      expect((icon.center.dy - title.center.dy).abs(), lessThan(2));

      await tester.tap(button);
      await tester.pump();
      expect(session.refreshes, 1);
      expect(find.byType(SnackBar), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('is off while the machine is busy', (tester) async {
      await start(tester);
      await openTab(tester, 'PC Card');
      session.publish(session.state.copyWith(busy: true));
      await tester.pump();
      expect(tester.widget<IconButton>(button).onPressed, isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('stays, with the reason, when the slot is empty', (
      tester,
    ) async {
      await start(tester);
      await openTab(tester, 'PC Card');
      session.publish(
        session.state.copyWith(
          pcCardFiles: const [],
          module: session.state.module!.copyWith(pcCardInserted: false),
        ),
      );
      await tester.pump();
      expect(find.text('PC Card (0)'), findsOneWidget);
      expect(find.text('Not Inserted'), findsOneWidget);
      expect(tester.widget<IconButton>(button).onPressed, isNotNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('is there with a module, card or no card', (tester) async {
      await start(tester);
      final tab = find.widgetWithText(Tab, 'PC Card');
      final module = session.state.module!;
      session.publish(
        const MachineSessionState(status: machine.ConnectionState.connected),
      );
      await tester.pump();
      expect(tab, findsNothing);

      session.publish(
        session.state.copyWith(module: module.copyWith(pcCardInserted: false)),
      );
      await tester.pump();
      await openTab(tester, 'PC Card');
      expect(find.text('Not Inserted'), findsOneWidget);
      await tester.tap(button);
      await tester.pump();
      expect(session.refreshes, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('says so when the card cannot be read', (tester) async {
      await start(tester);
      session.succeeds = false;
      await openTab(tester, 'PC Card');
      await tester.tap(button);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Could not read PC Card'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}
