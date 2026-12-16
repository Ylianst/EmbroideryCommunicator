import 'package:embroidery_communicator/app.dart';
import 'package:embroidery_communicator/domain/models/embroidery_file.dart';
import 'package:embroidery_communicator/domain/models/enums.dart' as machine;
import 'package:embroidery_communicator/domain/models/firmware_info.dart';
import 'package:embroidery_communicator/protocol/machine_controller.dart';
import 'package:embroidery_communicator/protocol/protocol_timing.dart';
import 'package:embroidery_communicator/state/session.dart';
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
    pcCardPresent: true,
    pcCardFiles: [EmbroideryFile(fileId: 0, fileName: 'Rose')],
  );

  void publish(MachineSessionState value) => state = value;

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

    test('an empty slot empties the list and leaves the tab', () async {
      await connect(['Rose']);
      device.insert(null);
      expect(await notifier.refreshPcCard(), isTrue);
      expect(names(), isEmpty);
      expect(state().module!.pcCardInserted, isFalse);
      expect(state().module!.version, 'NMMV03.01');
      expect(state().pcCardPresent, isTrue);

      device.insert(['Dragon']);
      expect(await notifier.refreshPcCard(), isTrue);
      expect(names(), ['Dragon']);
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
