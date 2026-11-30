import 'dart:async';
import 'dart:typed_data';

import 'package:embroidery_communicator/domain/models/enums.dart';
import 'package:embroidery_communicator/protocol/machine_controller.dart';
import 'package:embroidery_communicator/protocol/relay/relay_engine.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_relay.dart';

void main() {
  late FakeRelay relay;
  late RelayEngine engine;

  setUp(() async {
    relay = FakeRelay();
    await relay.connect();
    engine = RelayEngine(relay, timing: RelayTiming.fast);
    engine.attach();
  });

  tearDown(() async {
    await engine.detach();
    await relay.close();
  });

  void putBytes(int addr, List<int> bytes) {
    for (var i = 0; i < bytes.length; i++) {
      relay.memory[addr + i] = bytes[i];
    }
  }

  test('read decodes 32 bytes from a RDAT frame', () async {
    final expected = List.generate(32, (i) => (i * 3 + 1) & 0xFF);
    putBytes(0x200100, expected);
    final result = await engine.read(0x200100);
    expect(result.success, isTrue);
    expect(result.binaryData, expected);
    expect(relay.requestLog, contains('READ'));
  });

  test('largeRead decodes 256 binary bytes from a LDAT frame', () async {
    final expected = List.generate(256, (i) => (200 - i) & 0xFF);
    putBytes(0x024000, expected);
    final result = await engine.largeRead(0x024000);
    expect(result.binaryData, expected);
  });

  test('write then read round-trips through the relay', () async {
    final data = Uint8List.fromList([0x11, 0x22, 0x33, 0x44]);
    expect((await engine.write(0x0201E0, data)).success, isTrue);
    final back = await engine.read(0x0201E0);
    expect(back.binaryData!.sublist(0, 4), data);
  });

  test('sum returns the relay checksum', () async {
    putBytes(0x200100, [0xAE, 0x01]);
    final result = await engine.sum(0x200100, 2);
    expect(int.parse(result.response!, radix: 16), 0xAF);
  });

  test('upload writes 256 aligned bytes', () async {
    final data = Uint8List.fromList(List.generate(256, (i) => (i ^ 0x33) & 0xFF));
    expect((await engine.upload(0x028F00, data)).success, isTrue);
    for (var i = 0; i < 256; i++) {
      expect(relay.memory[0x028F00 + i], data[i]);
    }
  });

  test('session and reset handshakes succeed', () async {
    expect((await engine.protocolReset()).success, isTrue);
    expect((await engine.sessionStart()).success, isTrue);
    expect((await engine.sessionEnd()).success, isTrue);
    expect(relay.requestLog, containsAll(['RSET', 'SOPE', 'SCLO']));
  });

  test(
    'reports actual baud and verifies requested remote transitions',
    () async {
      expect((await engine.readBaudRate()).response, '57600');
      for (final baud in [115200, 19200, 57600]) {
        final result = await engine.changeBaudRate(baud);
        expect(result.success, isTrue, reason: result.errorMessage);
        expect(result.response, '$baud');
        expect(relay.baudRate, baud);
      }
    },
  );

  test('does not send BAUD to old relays that ignore rate requests', () async {
    relay.baudChangeSupported = false;
    expect((await engine.readBaudRate()).success, isTrue);
    expect((await engine.changeBaudRate(115200)).success, isFalse);
    expect(relay.requestLog, isNot(contains('BAUD')));
  });

  test(
    'rejects baud errors and success acknowledgements at the wrong rate',
    () async {
      await engine.readBaudRate();
      relay.baudChangeError = 'Baud switch failed';
      var result = await engine.changeBaudRate(115200);
      expect(result.success, isFalse);
      expect(result.errorMessage, contains('Baud switch failed'));
      relay.baudChangeError = null;
      relay.ignoreBaudChange = true;
      result = await engine.changeBaudRate(115200);
      expect(result.success, isFalse);
      expect(result.errorMessage, contains('reported 57600'));
    },
  );

  test('block read stitches large reads and verifies checksum', () async {
    final expected = List.generate(512, (i) => (i * 7) & 0xFF);
    putBytes(0x030000, expected);
    final result = await engine.readMemoryBlockChecked(0x030000, 512);
    expect(result.success, isTrue);
    expect(result.binaryData, expected);
  });

  test('MachineController works over the relay engine', () async {
    putBytes(0x57FF80, [0xB4, 0xA5]); // sewing mode
    putBytes(0x024080, [2]); // two files
    putBytes(0x0240B9, [0xA4, 0x86]);
    for (final entry in [
      [0x0240D5, 'Alpha'],
      [0x0240D5 + 32, 'Beta'],
    ]) {
      final addr = entry[0] as int;
      final name = entry[1] as String;
      for (var i = 0; i < name.length; i++) {
        relay.memory[addr + i] = name.codeUnitAt(i);
      }
    }

    final controller = MachineController(engine, timing: ControllerTiming.fast);
    final files = await controller
        .readEmbroideryFiles(StorageLocation.embroideryModuleMemory);

    expect(files, isNotNull);
    expect(files!.map((f) => f.fileName), ['Alpha', 'Beta']);
  });

  Future<void> prepareFirmware() async {
    putBytes(0x200100, 'NMMV04.04'.codeUnits);
    final result = await engine.prepareFirmware(SessionMode.sewingMachine);
    expect(result.success, isTrue, reason: result.errorMessage);
  }

  test('firmware bank waits for acknowledged pages and final completion', () async {
    await prepareFirmware();
    final counts = <int>[];
    final pages = [Uint8List(256)..fillRange(0, 256, 0xA5), Uint8List(256)];
    final result = await engine.downloadBank(
      0x20, pages, progress: (done, _) => counts.add(done),
    );
    expect(result.success, isTrue, reason: result.errorMessage);
    expect(counts, [0, 1, 2]);
    expect(relay.programmedPages, 2);
    expect(relay.memory[0x200000], 0xA5);
    expect(relay.memory[0x200100], 0);
    expect(relay.requestLog, isNot(contains('UPLD')));
  });

  test('firmware cancellation bypasses the bank mutex and stops at a page boundary', () async {
    await prepareFirmware();
    var cancel = false;
    final result = await engine.downloadBank(
      0x20, [Uint8List(256), Uint8List(256)],
      cancelled: () => cancel,
      progress: (done, _) => cancel = done == 1,
    );
    expect(result.success, isFalse);
    expect(result.errorMessage, contains('cancelled'));
    expect(relay.requestLog, contains('BCAN'));
    expect(relay.programmedPages, 1);
  });

  test('page progress refreshes the timeout for a long bank transfer', () async {
    await engine.detach();
    engine = RelayEngine(relay,
      timing: const RelayTiming(requestTimeout: Duration(milliseconds: 300)))..attach();
    relay.firmwarePageDelay = const Duration(milliseconds: 100);
    await prepareFirmware();
    final started = DateTime.now();
    final result = await engine.downloadBank(0x20,
      List.generate(4, (_) => Uint8List(256)));
    expect(result.success, isTrue, reason: result.errorMessage);
    expect(DateTime.now().difference(started), greaterThan(const Duration(milliseconds: 300)));
  });

  test('missing final bank acknowledgement times out instead of reporting success', () async {
    await engine.detach();
    engine = RelayEngine(relay,
      timing: const RelayTiming(requestTimeout: Duration(milliseconds: 100)))..attach();
    await prepareFirmware();
    relay.omitFinalBankAck = true;
    final result = await engine.downloadBank(0x20, [Uint8List(256)]);
    expect(result.success, isFalse);
    expect(result.errorMessage, contains('timeout'));
  });

  test('rejects invalid progress and success without every page acknowledgement', () async {
    await prepareFirmware();
    relay.firmwareProgressOverride = 'FFFF';
    var result = await engine.downloadBank(0x20, [Uint8List(256)]);
    expect(result.success, isFalse);
    expect(result.errorMessage, contains('Out-of-order'));
    await Future<void>.delayed(Duration.zero);
    relay.firmwareProgressOverride = null;
    relay.incompleteBankAck = true;
    result = await engine.downloadBank(0x20, [Uint8List(256)]);
    expect(result.success, isFalse);
    expect(result.errorMessage, contains('incomplete'));
  });

  test('network loss completes an active firmware request explicitly', () async {
    await prepareFirmware();
    final result = await engine.downloadBank(
      0x20, [Uint8List(256), Uint8List(256)],
      progress: (done, _) {
        if (done == 1) unawaited(relay.close());
      },
    );
    expect(result.success, isFalse);
    expect(result.errorMessage, contains('Connection closed'));
    expect(relay.programmedPages, 1);
  });

  test('send failures are surfaced without waiting for a request timeout', () async {
    relay.failSend = true;
    final result = await engine.protocolReset();
    expect(result.success, isFalse);
    expect(result.errorMessage, contains('Send failed'));
  });
}
