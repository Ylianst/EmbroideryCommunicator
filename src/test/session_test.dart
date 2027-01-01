import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:embroidery_communicator/domain/models/enums.dart';
import 'package:embroidery_communicator/protocol/machine_controller.dart';
import 'package:embroidery_communicator/domain/models/firmware_image.dart';
import 'package:embroidery_communicator/protocol/firmware_transfer.dart';
import 'package:embroidery_communicator/protocol/protocol_timing.dart';
import 'package:embroidery_communicator/state/session.dart';
import 'package:embroidery_communicator/state/preferences.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_machine.dart';
import 'support/fake_relay.dart';
import 'support/firmware_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('baud preference persists across app sessions', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final first = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    expect(first.read(preferredBaudRateProvider), 115200);
    await first.read(preferredBaudRateProvider.notifier).select(0);
    first.dispose();
    final second = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(second.dispose);
    expect(second.read(preferredBaudRateProvider), 0);
  });
  test('connect detects the machine and loads empty file lists', () async {
    final fake = FakeMachine();
    fake.memory[0x57FF80] = 0xB4; // sewing mode marker
    fake.memory[0x57FF81] = 0xA5;
    fake.memory[0x024080] = 0; // zero files

    final container = ProviderContainer(
      overrides: [
        transportFactoryProvider.overrideWithValue(
          (port, {int baudRate = 19200}) => fake,
        ),
        protocolTimingProvider.overrideWithValue(ProtocolTiming.fast),
        controllerTimingProvider.overrideWithValue(ControllerTiming.fast),
      ],
    );
    addTearDown(container.dispose);

    await container.read(machineSessionProvider.notifier).connect('COM-TEST');

    final state = container.read(machineSessionProvider);
    expect(state.isConnected, isTrue);
    expect(state.moduleFiles, isEmpty);
    expect(state.module?.pcCardInserted, isFalse);
    expect(state.baudRate, 115200);
    expect(fake.commandLog, contains('J02'));
    expect(
      fake.commandLog.indexOf('J02'),
      lessThan(fake.commandLog.indexWhere((c) => c.startsWith('R200100'))),
    );
  });

  test('saved baud preferences override the new default', () async {
    for (final baud in [0, 19200, 57600, 115200]) {
      SharedPreferences.setMockInitialValues({'baud_rate': baud});
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      );
      expect(container.read(preferredBaudRateProvider), baud);
      container.dispose();
    }
  });

  test(
    'detects a machine already at 115200 without changing its rate',
    () async {
      final attempts = <int>[];
      final fake = FakeMachine()..baudRate = 115200;
      final container = ProviderContainer(
        overrides: [
          transportFactoryProvider.overrideWithValue((
            port, {
            int baudRate = 19200,
          }) {
            attempts.add(baudRate);
            return baudRate == 115200 ? fake : _SilentTransport();
          }),
          protocolTimingProvider.overrideWithValue(ProtocolTiming.fast),
          controllerTimingProvider.overrideWithValue(ControllerTiming.fast),
        ],
      );
      addTearDown(container.dispose);
      await container.read(machineSessionProvider.notifier).connect('COM-TEST');
      expect(attempts, [19200, 57600, 115200]);
      expect(container.read(machineSessionProvider).baudRate, 115200);
      expect(fake.commandLog.where((c) => c.startsWith('J')), isEmpty);
    },
  );

  test(
    'applies selection on connect and immediately while connected',
    () async {
      final fake = FakeMachine();
      final container = ProviderContainer(
        overrides: [
          transportFactoryProvider.overrideWithValue(
            (port, {int baudRate = 19200}) => fake,
          ),
          protocolTimingProvider.overrideWithValue(ProtocolTiming.fast),
          controllerTimingProvider.overrideWithValue(ControllerTiming.fast),
        ],
      );
      addTearDown(container.dispose);
      final notifier = container.read(machineSessionProvider.notifier);
      await notifier.selectBaudRate(115200);
      await notifier.connect('COM-TEST');
      expect(container.read(machineSessionProvider).baudRate, 115200);
      expect(
        fake.commandLog.indexOf('J02'),
        lessThan(fake.commandLog.indexWhere((c) => c.startsWith('R200100'))),
      );
      expect((await notifier.selectBaudRate(19200)).success, isTrue);
      expect(container.read(machineSessionProvider).baudRate, 19200);
      final changes = fake.commandLog.where((c) => c.startsWith('J')).length;
      await notifier.selectBaudRate(0);
      expect(fake.commandLog.where((c) => c.startsWith('J')).length, changes);
      expect(container.read(machineSessionProvider).baudRate, 19200);
      fake.baudChangeConfirmed = false;
      expect((await notifier.selectBaudRate(115200)).success, isFalse);
      // A rate the machine will not take must not cost the connection. The
      // preference is remembered, so disconnecting here would happen again on
      // every connect, with no way back to a working link from inside the app.
      final refused = container.read(machineSessionProvider);
      expect(refused.isConnected, isTrue);
      expect(refused.baudRate, 19200);
      expect(fake.isOpen, isTrue);
      expect(fake.baudRate, 19200);
    },
  );

  test(
    'a saved rate the machine refuses still leaves a usable connection',
    () async {
      final fake = FakeMachine()..baudChangeConfirmed = false;
      fake.memory[0x57FF80] = 0xB4;
      fake.memory[0x57FF81] = 0xA5;
      fake.memory[0x024080] = 0;
      SharedPreferences.setMockInitialValues({'flutter.baud_rate': 115200});
      final prefs = await SharedPreferences.getInstance();

      final container = ProviderContainer(
        overrides: [
          transportFactoryProvider.overrideWithValue(
            (port, {int baudRate = 19200}) => fake,
          ),
          protocolTimingProvider.overrideWithValue(ProtocolTiming.fast),
          controllerTimingProvider.overrideWithValue(ControllerTiming.fast),
          sharedPreferencesProvider.overrideWithValue(prefs),
        ],
      );
      addTearDown(container.dispose);

      await container.read(machineSessionProvider.notifier).connect('COM-TEST');

      final state = container.read(machineSessionProvider);
      expect(state.isConnected, isTrue, reason: state.message);
      expect(state.baudRate, 19200);
      expect(state.busy, isFalse);
      expect(fake.isOpen, isTrue);
      // The link still carries commands after the refused change.
      final jAt = fake.commandLog.indexWhere((c) => c.startsWith('J'));
      expect(jAt, greaterThanOrEqualTo(0));
      expect(
        fake.commandLog.skip(jAt + 1).where((c) => c.startsWith('R')),
        isNotEmpty,
      );
    },
  );

  test('connect fails cleanly when no machine answers', () async {
    // A fake that never echoes, so protocol reset fails fast.
    final silent = _SilentTransport();

    final container = ProviderContainer(
      overrides: [
        transportFactoryProvider.overrideWithValue(
          (port, {int baudRate = 19200}) => silent,
        ),
        protocolTimingProvider.overrideWithValue(ProtocolTiming.fast),
        controllerTimingProvider.overrideWithValue(ControllerTiming.fast),
      ],
    );
    addTearDown(container.dispose);

    await container.read(machineSessionProvider.notifier).connect('COM-TEST');

    final state = container.read(machineSessionProvider);
    expect(state.isConnected, isFalse);
    expect(state.isError, isTrue);
  });

  test(
    'firmware download cancellation releases busy state without disconnecting',
    () async {
      final fake = FakeMachine();
      final image = FirmwareImage.decode(firmwareFixture());
      for (var i = 0; i < image.banks.single.payload.length; i++) {
        fake.memory[0x200000 + i] = image.banks.single.payload[i];
      }
      fake.memory[0x57FF80] = 0xB4;
      fake.memory[0x57FF81] = 0xA5;
      final container = ProviderContainer(
        overrides: [
          transportFactoryProvider.overrideWithValue(
            (port, {int baudRate = 19200}) => fake,
          ),
          protocolTimingProvider.overrideWithValue(ProtocolTiming.fast),
          controllerTimingProvider.overrideWithValue(ControllerTiming.fast),
        ],
      );
      addTearDown(container.dispose);
      final notifier = container.read(machineSessionProvider.notifier);
      await notifier.connect('COM-TEST');
      container.read(trafficLogProvider).recordEvents = true;
      final result = await notifier.runFirmware(
        target: SessionMode.sewingMachine,
        operation: FirmwareOperation.download,
        progress: (done, _, _) {
          expect(container.read(machineSessionProvider).busy, isTrue);
          expect(container.read(trafficLogProvider).recordEvents, isFalse);
          if (done >= 256) notifier.cancelFirmware();
        },
      );
      expect(result.success, isFalse);
      expect(result.binaryData, isNull);
      expect(result.errorMessage, contains('cancelled'));
      expect(container.read(machineSessionProvider).busy, isFalse);
      expect(container.read(machineSessionProvider).isConnected, isTrue);
      expect(container.read(trafficLogProvider).recordEvents, isTrue);
      expect(fake.isOpen, isTrue);
      expect(fake.commandLog, isNot(contains('H')));
    },
  );
  for (final (version, moduleState, putAway) in [
    ('NMMV05.12', 0xEE, true),
    ('NMMV03.01', 0xEE, true),
    ('NMMV05.12', 0x01, false),
    ('NMMV02.10', 0xEE, false),
  ]) {
    test(
      '$version with its module state at $moduleState ${putAway ? "has" : "does not have"} a module put away',
      () async {
        final fake = FakeMachine()..moduleAnswers = false;
        fake.memory.addAll({
          0x57FF80: 0xB4,
          0x57FF81: 0xA5,
          0x114D78: moduleState,
          for (final (i, c) in '$version\x00'.codeUnits.indexed) 0x200100 + i: c,
        });
        final container = ProviderContainer(
          overrides: [
            transportFactoryProvider.overrideWithValue(
              (port, {int baudRate = 19200}) => fake,
            ),
            protocolTimingProvider.overrideWithValue(ProtocolTiming.fast),
            controllerTimingProvider.overrideWithValue(ControllerTiming.fast),
          ],
        );
        addTearDown(container.dispose);
        final notifier = container.read(machineSessionProvider.notifier);
        await notifier.connect('COM-TEST');
        var session = container.read(machineSessionProvider);
        expect(session.isConnected, isTrue);
        expect(session.module, isNull);
        expect(session.modulePutAway, putAway);

        // The embroidery button pressed.
        fake.moduleAnswers = true;
        fake.onCommand = (command) {
          if (command == 'TrMEYQ') fake.memory[0x57FF80] = 0;
          if (command == 'TrME') fake.memory[0x57FF80] = 0xB4;
        };
        await notifier.refresh();
        session = container.read(machineSessionProvider);
        expect(session.module, isNotNull);
        expect(session.modulePutAway, isFalse);
      },
    );
  }
  for (final refused in [false, true]) {
    test(
      'module firmware at 19200 baud ${refused ? "says so if the rate is refused" : "is read at 57600, and the rate put back"}',
      () async {
        // A module's page loses 111 bytes at 19200 baud, as measured.
        final fake = FakeMachine()
          ..largeReadOmittedRange = (start: 100, end: 211)
          ..largeReadOmittedBelow = 57600;
        for (var i = 0; i < 0x80000; i++) {
          fake.memory[0x200000 + i] = (i ^ (i >> 8)) & 0xFF;
        }
        fake.memory.addAll({
          for (final (i, c) in 'SRMV03.01\x00'.codeUnits.indexed) 0x200100 + i: c,
        });
        final container = ProviderContainer(
          overrides: [
            transportFactoryProvider.overrideWithValue(
              (port, {int baudRate = 19200}) => fake,
            ),
            protocolTimingProvider.overrideWithValue(ProtocolTiming.fast),
            controllerTimingProvider.overrideWithValue(ControllerTiming.fast),
          ],
        );
        addTearDown(container.dispose);
        final notifier = container.read(machineSessionProvider.notifier);
        await notifier.connect('COM-TEST');
        await notifier.selectBaudRate(19200);
        expect(fake.baudRate, 19200);
        fake.baudChangeConfirmed = !refused;
        final seen = <int>{};
        final result = await notifier.runFirmware(
          target: SessionMode.embroideryModule,
          operation: FirmwareOperation.download,
          progress: (_, _, _) => seen.add(fake.baudRate),
        );
        expect(result.success, !refused, reason: result.errorMessage);
        if (refused) {
          expect(result.errorMessage, contains('57600'));
          expect(seen, isEmpty);
        } else {
          final image = FirmwareImage.decode(result.binaryData!);
          expect(image.version, 'SRMV03.01');
          expect(image.banks.first.paddedData()[150], 150);
          expect(seen, {57600});
        }
        expect(fake.baudRate, 19200);
        expect(container.read(machineSessionProvider).baudRate, 19200);
        expect(container.read(machineSessionProvider).busy, isFalse);
      },
    );
  }
  for (final pageStatus in ['OE', 'VE']) {
    test(
      'firmware upload $pageStatus releases halted connection and requires restart',
      () async {
        final fake = FakeMachine();
        final image = FirmwareImage.decode(firmwareFixture());
        final padded = image.banks.single.paddedData();
        for (var i = 0; i < padded.length; i++) {
          fake.memory[0x200000 + i] = padded[i];
        }
        fake.memory[0x57FF80] = 0xB4;
        fake.memory[0x57FF81] = 0xA5;
        final container = ProviderContainer(
          overrides: [
            transportFactoryProvider.overrideWithValue(
              (port, {int baudRate = 19200}) => fake,
            ),
            protocolTimingProvider.overrideWithValue(ProtocolTiming.fast),
            controllerTimingProvider.overrideWithValue(ControllerTiming.fast),
          ],
        );
        addTearDown(container.dispose);
        final notifier = container.read(machineSessionProvider.notifier);
        await notifier.connect('COM-TEST');
        fake.bankPageStatus = pageStatus;
        container.read(trafficLogProvider).recordEvents = true;
        final result = await notifier.runFirmware(
          image: image,
          target: image.target,
          operation: FirmwareOperation.upload,
          progress: (_, _, _) {
            expect(container.read(machineSessionProvider).busy, isTrue);
            expect(container.read(trafficLogProvider).recordEvents, isFalse);
          },
        );
        expect(result.success, pageStatus == 'OE');
        expect(result.errorMessage ?? result.response, contains('Power-cycle'));
        expect(container.read(machineSessionProvider).isConnected, isFalse);
        expect(container.read(machineSessionProvider).busy, isFalse);
        expect(fake.isOpen, isFalse);
        expect(container.read(trafficLogProvider).recordEvents, isTrue);
      },
    );
  }
  for (final error in [null, 'PB expected O, got V']) {
    test(
      'remote firmware upload ${error ?? "success"} disconnects and requires restart',
      () async {
        final relay = FakeRelay();
        await relay.connect();
        final image = FirmwareImage.decode(firmwareFixture());
        final padded = image.banks.single.paddedData();
        for (var i = 0; i < padded.length; i++) {
          relay.memory[0x200000 + i] = padded[i];
        }
        relay.memory[0x57FF80] = 0xB4;
        relay.memory[0x57FF81] = 0xA5;
        final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        final sockets = <Socket>[];
        final subscriptions = <StreamSubscription<Uint8List>>[];
        final closed = Completer<void>();
        final listener = server.listen((socket) {
          sockets.add(socket);
          subscriptions.add(relay.incoming.listen(socket.add));
          subscriptions.add(
            socket.listen(
              (data) => unawaited(relay.send(data)),
              onDone: () {
                unawaited(relay.close());
                if (!closed.isCompleted) closed.complete();
              },
            ),
          );
        });
        addTearDown(() async {
          for (final subscription in subscriptions) {
            await subscription.cancel();
          }
          for (final socket in sockets) {
            socket.destroy();
          }
          await listener.cancel();
          await server.close();
          await relay.close();
        });
        final container = ProviderContainer(
          overrides: [
            controllerTimingProvider.overrideWithValue(ControllerTiming.fast),
          ],
        );
        addTearDown(container.dispose);
        final notifier = container.read(machineSessionProvider.notifier);
        await notifier.connectNetwork('127.0.0.1', server.port);
        expect(container.read(machineSessionProvider).isConnected, isTrue);
        expect(container.read(machineSessionProvider).baudRate, 115200);
        expect(relay.requestLog, containsAllInOrder(['GCFG', 'BAUD']));
        expect((await notifier.selectBaudRate(115200)).success, isTrue);
        expect(container.read(machineSessionProvider).baudRate, 115200);
        expect(relay.baudRate, 115200);
        relay.bankError = error;
        final result = await notifier.runFirmware(
          image: image,
          target: image.target,
          operation: FirmwareOperation.upload,
        );
        expect(result.success, error == null, reason: result.errorMessage);
        expect(result.errorMessage ?? result.response, contains('Power-cycle'));
        expect(container.read(machineSessionProvider).isConnected, isFalse);
        expect(container.read(machineSessionProvider).busy, isFalse);
        await closed.future.timeout(const Duration(seconds: 2));
        expect(relay.isConnected, isFalse);
        expect(relay.requestLog, containsAllInOrder(['GCFG', 'FWRD', 'PBAN']));
        expect(relay.requestLog.last, 'PBAN');
      },
    );
  }
}

/// A transport that opens but never responds — used to exercise the failure path.
class _SilentTransport extends FakeMachine {
  @override
  Future<void> send(Uint8List data) async {
    // Swallow everything: no echo, no response.
  }
}
