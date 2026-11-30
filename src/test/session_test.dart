import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:embroidery_communicator/domain/models/enums.dart';
import 'package:embroidery_communicator/protocol/machine_controller.dart';
import 'package:embroidery_communicator/domain/models/firmware_image.dart';
import 'package:embroidery_communicator/protocol/firmware_transfer.dart';
import 'package:embroidery_communicator/protocol/protocol_timing.dart';
import 'package:embroidery_communicator/state/session.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_machine.dart';
import 'support/fake_relay.dart';
import 'support/firmware_fixture.dart';

void main() {
  test('connect detects the machine and loads empty file lists', () async {
    final fake = FakeMachine();
    fake.memory[0x57FF80] = 0xB4; // sewing mode marker
    fake.memory[0x57FF81] = 0xA5;
    fake.memory[0x024080] = 0; // zero files

    final container = ProviderContainer(overrides: [
      transportFactoryProvider
          .overrideWithValue((port, {int baudRate = 19200}) => fake),
      protocolTimingProvider.overrideWithValue(ProtocolTiming.fast),
      controllerTimingProvider.overrideWithValue(ControllerTiming.fast),
    ]);
    addTearDown(container.dispose);

    await container.read(machineSessionProvider.notifier).connect('COM-TEST');

    final state = container.read(machineSessionProvider);
    expect(state.isConnected, isTrue);
    expect(state.moduleFiles, isEmpty);
    expect(state.pcCardPresent, isFalse);
  });

  test('connect fails cleanly when no machine answers', () async {
    // A fake that never echoes, so protocol reset fails fast.
    final silent = _SilentTransport();

    final container = ProviderContainer(overrides: [
      transportFactoryProvider
          .overrideWithValue((port, {int baudRate = 19200}) => silent),
      protocolTimingProvider.overrideWithValue(ProtocolTiming.fast),
      controllerTimingProvider.overrideWithValue(ControllerTiming.fast),
    ]);
    addTearDown(container.dispose);

    await container.read(machineSessionProvider.notifier).connect('COM-TEST');

    final state = container.read(machineSessionProvider);
    expect(state.isConnected, isFalse);
    expect(state.isError, isTrue);
  });

  test('firmware download cancellation releases busy state without disconnecting', () async {
    final fake = FakeMachine();
    final image = FirmwareImage.decode(firmwareFixture());
    for (var i = 0; i < image.banks.single.payload.length; i++) {
      fake.memory[0x200000 + i] = image.banks.single.payload[i];
    }
    fake.memory[0x57FF80] = 0xB4;
    fake.memory[0x57FF81] = 0xA5;
    final container = ProviderContainer(overrides: [
      transportFactoryProvider.overrideWithValue((port, {int baudRate = 19200}) => fake),
      protocolTimingProvider.overrideWithValue(ProtocolTiming.fast),
      controllerTimingProvider.overrideWithValue(ControllerTiming.fast),
    ]);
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
  });
  for (final pageStatus in ['OE', 'VE']) {
    test('firmware upload $pageStatus releases halted connection and requires restart', () async {
      final fake = FakeMachine();
      final image = FirmwareImage.decode(firmwareFixture());
      final padded = image.banks.single.paddedData();
      for (var i = 0; i < padded.length; i++) {
        fake.memory[0x200000 + i] = padded[i];
      }
      fake.memory[0x57FF80] = 0xB4;
      fake.memory[0x57FF81] = 0xA5;
      final container = ProviderContainer(overrides: [
        transportFactoryProvider.overrideWithValue((port, {int baudRate = 19200}) => fake),
        protocolTimingProvider.overrideWithValue(ProtocolTiming.fast),
        controllerTimingProvider.overrideWithValue(ControllerTiming.fast),
      ]);
      addTearDown(container.dispose);
      final notifier = container.read(machineSessionProvider.notifier);
      await notifier.connect('COM-TEST');
      fake.bankPageStatus = pageStatus;
      container.read(trafficLogProvider).recordEvents = true;
      final result = await notifier.runFirmware(
        image: image, target: image.target, operation: FirmwareOperation.upload,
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
    });
  }
  for (final error in [null, 'PB expected O, got V']) {
    test('remote firmware upload ${error ?? "success"} disconnects and requires restart', () async {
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
        subscriptions.add(socket.listen(
          (data) => unawaited(relay.send(data)),
          onDone: () {
            unawaited(relay.close());
            if (!closed.isCompleted) closed.complete();
          },
        ));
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
      final container = ProviderContainer(overrides: [
        controllerTimingProvider.overrideWithValue(ControllerTiming.fast),
      ]);
      addTearDown(container.dispose);
      final notifier = container.read(machineSessionProvider.notifier);
      await notifier.connectNetwork('127.0.0.1', server.port);
      expect(container.read(machineSessionProvider).isConnected, isTrue);
      expect(container.read(machineSessionProvider).baudRate, isNull);
      relay.bankError = error;
      final result = await notifier.runFirmware(
        image: image, target: image.target, operation: FirmwareOperation.upload,
      );
      expect(result.success, error == null, reason: result.errorMessage);
      expect(result.errorMessage ?? result.response, contains('Power-cycle'));
      expect(container.read(machineSessionProvider).isConnected, isFalse);
      expect(container.read(machineSessionProvider).busy, isFalse);
      await closed.future.timeout(const Duration(seconds: 2));
      expect(relay.isConnected, isFalse);
      expect(relay.requestLog, containsAllInOrder(['GCFG', 'FWRD', 'PBAN']));
      expect(relay.requestLog.last, 'PBAN');
    });
  }
}

/// A transport that opens but never responds — used to exercise the failure path.
class _SilentTransport extends FakeMachine {
  @override
  Future<void> send(Uint8List data) async {
    // Swallow everything: no echo, no response.
  }
}
