import 'dart:typed_data';

import 'package:embroidery_communicator/domain/models/enums.dart';
import 'package:embroidery_communicator/domain/models/firmware_image.dart';
import 'package:embroidery_communicator/domain/models/firmware_package.dart';
import 'package:embroidery_communicator/l10n/app_localizations_fr.dart';
import 'package:embroidery_communicator/protocol/firmware_transfer.dart';
import 'package:embroidery_communicator/protocol/protocol_timing.dart';
import 'package:embroidery_communicator/protocol/relay/relay_engine.dart';
import 'package:embroidery_communicator/protocol/serial_protocol_engine.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_machine.dart';
import 'support/fake_relay.dart';
import 'support/firmware_fixture.dart';

void main() {
  late FakeMachine machine;
  late SerialProtocolEngine engine;
  late FirmwareImage image;
  late FirmwareTransfer transfer;

  setUp(() async {
    machine = FakeMachine();
    await machine.open();
    engine = SerialProtocolEngine(machine, timing: ProtocolTiming.fast)
      ..attach();
    image = FirmwareImage.decode(firmwareFixture());
    machine.memory[0x57FF80] = 0xB4;
    machine.memory[0x57FF81] = 0xA5;
    final padded = image.banks.single.paddedData();
    for (var i = 0; i < padded.length; i++) {
      machine.memory[0x200000 + i] = padded[i];
    }
    transfer = FirmwareTransfer(engine);
  });

  tearDown(() async {
    await engine.detach();
    await machine.close();
  });

  List<FirmwareCandidate> packageCandidates() => FirmwarePackage.decode(
    firmwarePackageFixture(),
  ).where((candidate) => candidate.image.target == image.target).toList();

  test(
    'French firmware verification emits translated progress and result',
    () async {
      final details = <String>[];
      final localized = FirmwareTransfer(
        engine,
        localizations: AppLocalizationsFr(),
      );
      final result = await localized.run(
        image: image,
        target: image.target,
        operation: FirmwareOperation.verify,
        progress: (_, _, detail) => details.add(detail),
      );
      expect(result.success, isTrue, reason: result.errorMessage);
      expect(result.response, 'Vérification du micrologiciel réussie');
      expect(
        details,
        contains('Comparaison des sommes de contrôle du micrologiciel'),
      );
      expect(
        details.any(
          (detail) => detail.startsWith('Vérification de la banque '),
        ),
        isTrue,
      );
      expect(machine.commandLog, isNot(contains('H')));
    },
  );

  test(
    'ZIP verification finds the matching model and reuses prefix requests',
    () async {
      final result = await transfer.run(
        candidates: packageCandidates(),
        target: image.target,
        operation: FirmwareOperation.verify,
      );
      expect(result.success, isTrue, reason: result.errorMessage);
      expect(
        result.response,
        contains('Found: Artista 165 / 170 / 180 - NMMV04.04 - English'),
      );
      expect(result.response, contains('test.BE'));
      expect(result.response, isNot(contains('185')));
      expect(machine.commandLog.where((c) => c.startsWith('L')).length, 256);
      expect(machine.commandLog, isNot(contains('H')));
    },
  );

  test('ZIP verification reports no match without programming', () async {
    machine.memory[0x200001] = 4;
    final result = await transfer.run(
      candidates: packageCandidates(),
      target: image.target,
      operation: FirmwareOperation.verify,
    );
    expect(result.success, isFalse);
    expect(result.errorMessage, contains('No firmware in the ZIP matches'));
    expect(machine.commandLog.where((c) => c.startsWith('L')).length, 1);
    expect(machine.commandLog.any((c) => c.startsWith('PB')), isFalse);
  });

  test(
    'ZIP verification lists ambiguous matches instead of selecting one',
    () async {
      final candidates = packageCandidates();
      final duplicate = FirmwareCandidate(
        filename: 'alias.BE',
        image: image,
        models: const ['185'],
        language: 'English',
      );
      final result = await transfer.run(
        candidates: [...candidates, duplicate],
        target: image.target,
        operation: FirmwareOperation.verify,
      );
      expect(result.success, isTrue, reason: result.errorMessage);
      expect(result.response, contains('Multiple checksum matches'));
      expect(result.response, contains('alias.BE'));
      expect(result.response, contains('test.BE'));
      expect(machine.commandLog.where((c) => c.startsWith('L')).length, 256);
    },
  );

  test('ZIP matching cancellation stops between checksum commands', () async {
    var cancel = false;
    final result = await transfer.run(
      candidates: packageCandidates(),
      target: image.target,
      operation: FirmwareOperation.verify,
      cancelled: () => cancel,
      progress: (done, _, _) => cancel = done > 0,
    );
    expect(result.success, isFalse);
    expect(result.errorMessage, contains('cancelled'));
    expect(machine.commandLog.where((c) => c.startsWith('L')).length, 1);
  });

  test(
    'ZIP matching handles different bank layouts without checking absent banks',
    () async {
      final extended = FirmwareCandidate(
        filename: 'extended.BE',
        image: FirmwareImage.decode(
          firmwareRecords([
            (address: 0x200000, payload: image.banks.single.payload),
            (address: 0x210000, payload: Uint8List.fromList([1])),
          ]),
        ),
        models: const ['185'],
        language: 'English',
      );
      final result = await transfer.run(
        candidates: [
          extended,
          packageCandidates().singleWhere((c) => c.models.contains('165')),
        ],
        target: image.target,
        operation: FirmwareOperation.verify,
      );
      expect(result.success, isTrue, reason: result.errorMessage);
      expect(result.response, contains('Found: Artista 165 / 170 / 180'));
      expect(machine.commandLog.where((c) => c.startsWith('L')).length, 257);
    },
  );

  test(
    'relay ZIP verification matches with shared checksum requests',
    () async {
      final relay = FakeRelay()..memory.addAll(machine.memory);
      await relay.connect();
      final remote = RelayEngine(relay)..attach();
      try {
        final result = await FirmwareTransfer(remote).run(
          candidates: packageCandidates(),
          target: image.target,
          operation: FirmwareOperation.verify,
        );
        expect(result.success, isTrue, reason: result.errorMessage);
        expect(result.response, contains('Found: Artista 165 / 170 / 180'));
        expect(
          relay.requestLog.where((request) => request == 'CSUM').length,
          256,
        );
        expect(relay.requestLog, isNot(contains('FWRD')));
      } finally {
        await remote.detach();
        await relay.close();
      }
    },
  );

  test(
    'verify sends all 256 growing prefixes, including untransmitted FF suffix',
    () async {
      final reported = <int>[];
      final result = await transfer.run(
        image: image,
        target: image.target,
        operation: FirmwareOperation.verify,
        progress: (done, total, detail) => reported.add(done),
      );
      expect(result.success, isTrue, reason: result.errorMessage);
      final sums = machine.commandLog.where((c) => c.startsWith('L')).toList();
      expect(sums.length, 256);
      expect(sums.first, 'L200000000100');
      expect(sums[1], 'L200000000200');
      expect(sums.last, 'L200000010000');
      expect(reported[1], 256);
      expect(reported[2], 768);
      expect(reported.last, 8421376);
      expect(transfer.requiresPowerCycle, isFalse);
      expect(machine.commandLog, isNot(contains('H')));
    },
  );

  test(
    'verify fails on stale bytes in an unsent partial-bank suffix',
    () async {
      machine.memory[0x200200] = 0;
      final result = await transfer.run(
        image: image,
        target: image.target,
        operation: FirmwareOperation.verify,
      );
      expect(result.success, isFalse);
      expect(result.errorMessage, contains('length 0x000300'));
      expect(machine.commandLog.where((c) => c.startsWith('L')).length, 3);
    },
  );

  test(
    'upload halts then uses PB with page padding, no baud change or launch',
    () async {
      machine.memory[0x200200] = 0x12; // Must remain unprogrammed.
      final result = await transfer.run(
        image: image,
        target: image.target,
        operation: FirmwareOperation.upload,
      );
      expect(result.success, isTrue, reason: result.errorMessage);
      expect(machine.commandLog, containsAllInOrder(['H', 'PB20']));
      expect(
        machine.commandLog.any((c) => c.startsWith('J') || c.startsWith('PS')),
        isFalse,
      );
      expect(machine.commandLog, isNot(contains('G')));
      expect(machine.commandLog, isNot(contains('S')));
      expect(machine.memory[0x200111], image.banks.single.payload[0x111]);
      expect(machine.memory[0x200112], 255);
      expect(machine.memory[0x2001FF], 255);
      expect(machine.memory[0x200200], 0x12);
      expect(transfer.requiresPowerCycle, isTrue);
    },
  );

  test(
    'wrong image target or processor identity never halts or programs',
    () async {
      var result = await transfer.run(
        image: image,
        target: SessionMode.embroideryModule,
        operation: FirmwareOperation.upload,
      );
      expect(result.success, isFalse);
      expect(machine.commandLog, isEmpty);
      machine.memory[0x200100] = 0;
      result = await transfer.run(
        image: image,
        target: image.target,
        operation: FirmwareOperation.upload,
      );
      expect(result.success, isFalse);
      expect(machine.commandLog, isNot(contains('H')));
      expect(transfer.requiresPowerCycle, isFalse);
    },
  );

  test('verify cancellation stops between checksum commands', () async {
    var cancel = false;
    final result = await transfer.run(
      image: image,
      target: image.target,
      operation: FirmwareOperation.verify,
      cancelled: () => cancel,
      progress: (done, _, _) => cancel = done > 0,
    );
    expect(result.success, isFalse);
    expect(result.errorMessage, contains('cancelled'));
    expect(machine.commandLog.where((c) => c.startsWith('L')).length, 1);
  });

  test('fast module upload requests readiness before H', () async {
    final module = FirmwareImage.decode(firmwareFixture(module: true));
    machine.memory[0x57FF80] = 0; // Already attached to module.
    final padded = module.banks.single.paddedData();
    for (var i = 0; i < padded.length; i++) {
      machine.memory[0x200000 + i] = padded[i];
    }
    // W requests 01; emulate the application asynchronously acknowledging 02.
    final subscription = machine.incoming.listen((_) {
      if (machine.memory[0xFFFEE0] == 1) machine.memory[0xFFFEE0] = 3;
    });
    final result = await transfer.run(
      image: module,
      target: module.target,
      operation: FirmwareOperation.upload,
      fastModuleSession: true,
    );
    await subscription.cancel();
    expect(result.success, isTrue, reason: result.errorMessage);
    expect(
      machine.commandLog,
      containsAllInOrder(['WFFFEE001?', 'RFFFEE0', 'H', 'PB20']),
    );
  });

  test(
    'module verification restores sewing session without programming',
    () async {
      final module = FirmwareImage.decode(firmwareFixture(module: true));
      machine.memory[0x57FF80] = 0;
      final padded = module.banks.single.paddedData();
      for (var i = 0; i < padded.length; i++) {
        machine.memory[0x200000 + i] = padded[i];
      }
      final result = await transfer.run(
        image: module,
        target: module.target,
        operation: FirmwareOperation.verify,
      );
      expect(result.success, isTrue, reason: result.errorMessage);
      expect(machine.rawSent.toString(), endsWith('TrME'));
      expect(transfer.requiresPowerCycle, isFalse);
    },
  );

  test(
    'slow connected module upload omits the fast-session flag exchange',
    () async {
      final module = FirmwareImage.decode(firmwareFixture(module: true));
      machine.memory[0x57FF80] = 0;
      final padded = module.banks.single.paddedData();
      for (var i = 0; i < padded.length; i++) {
        machine.memory[0x200000 + i] = padded[i];
      }
      final result = await transfer.run(
        image: module,
        target: module.target,
        operation: FirmwareOperation.upload,
      );
      expect(result.success, isTrue, reason: result.errorMessage);
      expect(machine.commandLog, containsAllInOrder(['H', 'PB20']));
      expect(machine.commandLog, isNot(contains('WFFFEE001?')));
    },
  );

  test(
    'relay verifies prefixes then uploads padded pages with acknowledged progress',
    () async {
      final relay = FakeRelay()..memory.addAll(machine.memory);
      await relay.connect();
      final relayEngine = RelayEngine(relay)..attach();
      try {
        final verifier = FirmwareTransfer(relayEngine);
        final result = await verifier.run(
          image: image,
          target: image.target,
          operation: FirmwareOperation.verify,
        );
        expect(result.success, isTrue, reason: result.errorMessage);
        expect(relay.requestLog.where((r) => r == 'CSUM').length, 256);
        relay.memory[0x200200] = 0x12;
        final reported = <int>[];
        final upload = await verifier.run(
          image: image,
          target: image.target,
          operation: FirmwareOperation.upload,
          progress: (done, _, _) => reported.add(done),
        );
        expect(upload.success, isTrue, reason: upload.errorMessage);
        expect(relay.requestLog, containsAllInOrder(['FWRD', 'PBAN']));
        expect(relay.requestLog, isNot(contains('UPLD')));
        expect(relay.requestLog, isNot(contains('BAUD')));
        expect(reported.last, 512);
        expect(relay.memory[0x200111], image.banks.single.payload[0x111]);
        expect(relay.memory[0x200112], 255);
        expect(relay.memory[0x2001FF], 255);
        expect(relay.memory[0x200200], 0x12);
        expect(verifier.requiresPowerCycle, isTrue);
      } finally {
        await relayEngine.detach();
        await relay.close();
      }
    },
  );

  test(
    'old relay is rejected before selecting or halting a firmware target',
    () async {
      final relay = FakeRelay()..firmwareSupported = false;
      await relay.connect();
      final remote = RelayEngine(relay)..attach();
      try {
        final uploader = FirmwareTransfer(remote);
        final result = await uploader.run(
          image: image,
          target: image.target,
          operation: FirmwareOperation.upload,
        );
        expect(result.success, isFalse);
        expect(result.errorMessage, contains('Update the relay/server'));
        expect(relay.requestLog, ['GCFG']);
        expect(relay.halted, isFalse);
        expect(uploader.requiresPowerCycle, isFalse);
      } finally {
        await remote.detach();
        await relay.close();
      }
    },
  );

  test(
    'download preserves all 48 candidate banks using only raw pages',
    () async {
      machine.memory[0x204000] = 0x12;
      machine.memory[0x580001] = 0x34;
      for (var address = 0x270000; address < 0x280000; address++) {
        machine.memory[address] = 255;
      }
      var done = 0;
      var total = 0;
      final result = await transfer.run(
        target: SessionMode.sewingMachine,
        operation: FirmwareOperation.download,
        progress: (d, t, _) {
          done = d;
          total = t;
        },
      );
      expect(result.success, isTrue, reason: result.errorMessage);
      expect(done, 3145728);
      expect(total, done);
      final snapshot = FirmwareImage.decode(result.binaryData!);
      expect(snapshot.isSnapshot, isTrue);
      expect(snapshot.banks.length, 48);
      for (final bank in snapshot.banks) {
        expect(
          bank.payload,
          List.generate(65536, (i) => machine.memory[bank.address + i] ?? 0),
        );
      }
      final reads = machine.commandLog.where((c) => c.startsWith('N')).toList();
      expect(reads.length, 12288);
      expect(reads.first, 'N200000');
      expect(reads.last, 'N5FFF00');
      expect(reads, contains('N204000'));
      expect(reads.any((c) => c.startsWith('N40')), isFalse);
      expect(machine.commandLog, isNot(contains('H')));
      expect(
        machine.commandLog.any((c) => c.startsWith('PB') || c.startsWith('W')),
        isFalse,
      );
      expect(transfer.requiresPowerCycle, isFalse);
    },
  );

  test(
    'failed raw download never falls back to masked R or returns an image',
    () async {
      machine.largeReadByteLimit = 145;
      final result = await transfer.run(
        target: SessionMode.sewingMachine,
        operation: FirmwareOperation.download,
      );
      expect(result.success, isFalse);
      expect(result.binaryData, isNull);
      expect(result.errorMessage, contains('0x200000'));
      expect(machine.commandLog, isNot(contains('R200000')));
      expect(machine.commandLog.where((c) => c.startsWith('N')), ['N200000']);
    },
  );

  test(
    'download cancellation discards partial data between raw pages',
    () async {
      var cancel = false;
      final result = await transfer.run(
        target: SessionMode.sewingMachine,
        operation: FirmwareOperation.download,
        cancelled: () => cancel,
        progress: (done, _, _) => cancel = done >= 256,
      );
      expect(result.success, isFalse);
      expect(result.errorMessage, contains('cancelled'));
      expect(result.binaryData, isNull);
      expect(machine.commandLog.where((c) => c.startsWith('N')).length, 1);
      expect(transfer.requiresPowerCycle, isFalse);
    },
  );

  test(
    'relay module download exports eight full banks and restores sewing session',
    () async {
      final relay = FakeRelay();
      final module = FirmwareImage.decode(firmwareFixture(module: true));
      for (var i = 0; i < module.banks.single.payload.length; i++) {
        relay.memory[0x200000 + i] = module.banks.single.payload[i];
      }
      relay.memory[0x204000] = 0x42;
      await relay.connect();
      final remote = RelayEngine(relay)..attach();
      try {
        final result = await FirmwareTransfer(remote).run(
          target: SessionMode.embroideryModule,
          operation: FirmwareOperation.download,
        );
        expect(result.success, isTrue, reason: result.errorMessage);
        final snapshot = FirmwareImage.decode(result.binaryData!);
        expect(
          snapshot.banks.map((bank) => bank.number),
          List.generate(8, (i) => 0x20 + i),
        );
        expect(snapshot.banks.first.payload[0x4000], 0x42);
        expect(
          snapshot.banks.every((bank) => bank.payload.length == 65536),
          isTrue,
        );
        expect(result.binaryData!.length, 524360);
        expect(relay.requestLog.where((c) => c == 'LRED').length, 2048);
        expect(relay.requestLog.last, 'SCLO');
        expect(relay.halted, isFalse);
        expect(relay.requestLog, isNot(contains('FWRD')));
      } finally {
        await remote.detach();
        await relay.close();
      }
    },
  );

  test(
    'old relay rejects extended snapshot before any selection or programming',
    () async {
      final payloads = [for (var i = 0; i < 48; i++) Uint8List(65536)];
      payloads.first.setAll(0, image.banks.single.payload);
      final snapshot = FirmwareImage.snapshot(
        target: SessionMode.sewingMachine,
        payloads: payloads,
      );
      final relay = FakeRelay()..firmwareSnapshotBanksSupported = false;
      await relay.connect();
      final remote = RelayEngine(relay)..attach();
      try {
        final uploader = FirmwareTransfer(remote);
        final result = await uploader.run(
          image: snapshot,
          target: snapshot.target,
          operation: FirmwareOperation.upload,
        );
        expect(result.success, isFalse);
        expect(result.errorMessage, contains('Update the relay/server'));
        expect(relay.requestLog, ['GCFG']);
        expect(uploader.requiresPowerCycle, isFalse);
        expect(relay.halted, isFalse);
      } finally {
        await remote.detach();
        await relay.close();
      }
    },
  );
}
