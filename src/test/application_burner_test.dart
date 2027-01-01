import 'dart:async';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:embroidery_communicator/protocol/application_burner.dart';
import 'package:embroidery_communicator/services/application_firmware.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/fake_boot_rom.dart';

void main() {
  late FakeBootRom rom;
  late ApplicationBurner burner;
  final stages = <BurnStage>[];
  final image = Uint8List.fromList([
    for (var i = 0; i < ApplicationBurner.length; i++)
      (i * 7 + (i >> 8)) & 0xFF,
  ]);

  setUp(() {
    stages.clear();
    rom = FakeBootRom()..install('NMMV03.01');
    burner = ApplicationBurner(
      rom,
      patience: const Duration(milliseconds: 200),
    );
  });
  tearDown(() async {
    await burner.dispose();
    await rom.close();
  });

  Future<void> burn({
    bool resume = false,
    bool Function()? cancelled,
    void Function(int, int)? onProgress,
  }) {
    rom.powerCycle();
    return burner.burn(
      image,
      wait: const Duration(milliseconds: 600),
      resume: resume,
      onStage: stages.add,
      onProgress: onProgress,
      cancelled: cancelled,
    );
  }

  Matcher fails(BurnFailure failure, [String detail = '']) => throwsA(
    isA<BurnException>()
        .having((e) => e.failure, 'failure', failure)
        .having((e) => e.detail, 'detail', contains(detail)),
  );

  test('writes the whole application flash, checks it and restarts', () async {
    final progress = <int>[];
    await burn(onProgress: (done, _) => progress.add(done));
    expect(rom.application, image);
    expect(rom.baudRate, 115200);
    expect(rom.log, ['J02', 'H', 'PB20', 'L200000200000', 'X']);
    expect(rom.overruns, 0);
    expect(stages, [
      BurnStage.powerCycle,
      BurnStage.preparing,
      BurnStage.writing,
      BurnStage.verifying,
    ]);
    expect(progress.first, 0);
    expect(progress.last, image.length);
    expect(progress.length, image.length ~/ 256 + 1);
  });

  test('burns a V5 machine too', () async {
    rom.install('NMMV05.02');
    await burn();
    expect(rom.application, image);
  });

  for (final version in ['NMMV01.47', 'NMMV02.08', 'NMMV04.04']) {
    test('refuses $version and lets the machine start again', () async {
      rom.install(version);
      final before = rom.application;
      await expectLater(burn(), fails(BurnFailure.incompatible, version));
      expect(rom.application, before);
      expect(rom.log, ['J02', 'H', 'X']);
    });
  }

  test('takes a machine with no version only to finish a burn', () async {
    rom.erase();
    await expectLater(burn(), fails(BurnFailure.incompatible));
    expect(rom.log, isNot(contains('PB20')));
    await burn(resume: true);
    expect(rom.application, image);
  });

  test('still refuses another version when finishing a burn', () async {
    rom.install('NMMV02.08');
    await expectLater(burn(resume: true), fails(BurnFailure.incompatible));
    expect(rom.log, isNot(contains('PB20')));
  });

  test('refuses the embroidery module', () async {
    rom.sewing = false;
    await expectLater(burn(), fails(BurnFailure.notSewingMachine));
    expect(rom.log, ['J02', 'H', 'X']);
  });

  test('refuses a flash the ROM cannot program', () async {
    for (final part in [null, (0x1F, 0x13), (0xC2, 0xA4)]) {
      rom
        ..flash = part
        ..log.clear();
      await expectLater(burn(), fails(BurnFailure.flash));
      expect(rom.log, isNot(contains('PB20')));
    }
  });

  test('takes the parts the ROM can program', () async {
    for (final part in [(0x1F, 0xD5), (0x01, 0xAD), (0x1F, 0xA4)]) {
      rom
        ..install('NMMV03.01')
        ..flash = part;
      await burn();
      expect(rom.application, image);
    }
  });

  test('carries on at 19200 if the machine will not change rate', () async {
    rom.refuseRate = true;
    await burn();
    expect(rom.baudRate, 19200);
    expect(rom.application, image);
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('says when the machine is never switched on', () async {
    await expectLater(
      burner.burn(image, wait: const Duration(milliseconds: 100)),
      fails(BurnFailure.noAnnouncement),
    );
  });

  test('says when the application started first', () async {
    rom.handsOver = true;
    await expectLater(burn(), fails(BurnFailure.missedStart));
  });

  test('reports a page that does not program', () async {
    rom.badPage = 0x210000;
    await expectLater(burn(), fails(BurnFailure.page, '210000'));
    expect(rom.log, isNot(contains('X')));
  });

  test('reports a burn that did not land, and does not start it', () async {
    rom.dropAt = 0x234567;
    await expectLater(burn(), fails(BurnFailure.checksum));
    expect(rom.log.last, 'L200000200000');
  });

  test('reports a machine that stops answering', () async {
    rom.silentFrom = 0x300000;
    await expectLater(burn(), fails(BurnFailure.link, '300000'));
  });

  test('reports a port that goes away', () async {
    rom.onPage = (address) {
      if (address == 0x280000) unawaited(rom.close());
    };
    await expectLater(burn(), fails(BurnFailure.link));
  });

  test('can be cancelled before anything is written, not after', () async {
    await expectLater(
      burner.burn(image, cancelled: () => true),
      fails(BurnFailure.cancelled),
    );
    await burn(cancelled: () => stages.contains(BurnStage.writing));
    expect(rom.application, image);
  });

  test('only V3 and V5 sewing machine firmware is accepted', () {
    for (final yes in ['NMMV03.00', 'NMMV03.01', 'NMMV05.04', 'NMMV05.10']) {
      expect(ApplicationBurner.accepts(yes), isTrue, reason: yes);
    }
    for (final no in [
      '', 'SRMV03.01', 'NMMV01.47', 'NMMV02.08', 'NMMV04.04', 'NMMV13.01', //
      'NMMV06.00', 'NMMV3.01',
    ]) {
      expect(ApplicationBurner.accepts(no), isFalse, reason: no);
    }
  });

  group('download', () {
    final file = Uint8List(ApplicationFirmware.size)
      ..setAll(ApplicationBurner.first, image);
    final digest = sha256.convert(file).toString();

    Future<Uint8List> fetch(
      Uint8List body, {
      int status = 200,
      bool Function()? cancelled,
    }) => ApplicationFirmware.v505.fetch(
      client: MockClient.streaming((request, _) async {
        expect(
          request.url.toString(),
          'https://deadhat.com/artista180firmware/v5.05_app_on_v3.bin',
        );
        return http.StreamedResponse(
          Stream.fromIterable([
            for (var i = 0; i < body.length; i += 0x100000)
              body.sublist(i, (i + 0x100000).clamp(0, body.length)),
          ]),
          status,
        );
      }),
      expected: digest,
      cancelled: cancelled,
    );

    test('returns the application flash of the expected file', () async {
      expect(await fetch(file), image);
    });

    test('refuses anything else', () async {
      await expectLater(fetch(file, status: 404), fails(BurnFailure.download));
      await expectLater(
        fetch(file.sublist(0, 0x500000)),
        fails(BurnFailure.download, 'bytes arrived'),
      );
      await expectLater(
        fetch(Uint8List(ApplicationFirmware.size + 1)),
        fails(BurnFailure.download, 'too long'),
      );
      final changed = Uint8List.fromList(file)..[0x345678] ^= 1;
      await expectLater(
        fetch(changed),
        fails(BurnFailure.download, 'SHA-256'),
      );
    });

    test('knows each version by its own file and checksum', () async {
      expect(
        [for (final f in ApplicationFirmware.values) f.version],
        ['5.12', '5.11', '5.10', '5.09', '5.07', '5.06', '5.05', '5.04', '3.01'],
      );
      for (final f in ApplicationFirmware.values) {
        expect(
          f.url.path,
          f == ApplicationFirmware.v301
              ? '/artista180firmware/NNMV03.01_sewing_machine.bin'
              : '/artista180firmware/v${f.version}_app_on_v3.bin',
        );
        expect(f.sha256Hex, matches(RegExp(r'^[0-9a-f]{64}$')));
      }
      expect(
        {for (final f in ApplicationFirmware.values) f.sha256Hex},
        hasLength(ApplicationFirmware.values.length),
      );
      // Without being told otherwise it wants the real file.
      await expectLater(
        ApplicationFirmware.v505.fetch(
          client: MockClient((_) async => http.Response.bytes(file, 200)),
        ),
        fails(BurnFailure.download, 'SHA-256'),
      );
    });

    test('can be cancelled', () async {
      await expectLater(
        fetch(file, cancelled: () => true),
        fails(BurnFailure.cancelled),
      );
    });
  });
}
