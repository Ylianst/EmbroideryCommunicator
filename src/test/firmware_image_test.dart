import 'dart:typed_data';

import 'package:embroidery_communicator/domain/models/enums.dart';
import 'package:embroidery_communicator/domain/models/firmware_image.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/firmware_fixture.dart';

void main() {
  for (final fileLength in [4095, 4096, 16383, 16384, 53247, 53248]) {
    test('decodes codec boundary file length $fileLength', () {
      final image = FirmwareImage.decode(
        firmwareFixture(length: fileLength - 16),
      );
      expect(image.target, SessionMode.sewingMachine);
      expect(image.version, 'NMMV04.04');
      expect(image.language, 'English');
      expect(image.banks.single.payload.length, fileLength - 16);
      expect(image.encode(), firmwareFixture(length: fileLength - 16));
      expect(image.banks.single.payload[42], 42);
      final padded = image.banks.single.paddedData();
      expect(padded[fileLength - 17], (fileLength - 17) & 255);
      expect(padded[fileLength - 16], 255);
    });
  }

  test('sorts records and preserves one-byte-short non-terminal bank', () {
    final first = FirmwareImage.decode(firmwareFixture()).banks.single.payload;
    final image = FirmwareImage.decode(
      firmwareRecords([
        (address: 0x3C0000, payload: Uint8List(256)),
        (address: 0x3B0000, payload: Uint8List(65535)),
        (address: 0x200000, payload: first),
      ]),
    );
    expect(image.banks.map((b) => b.address), [0x200000, 0x3B0000, 0x3C0000]);
    expect(image.banks[1].payload.length, 65535);
    expect(image.banks[1].paddedData().last, 255);
  });

  test('rejects malformed records, missing terminator and trailing bytes', () {
    final payload = FirmwareImage.decode(
      firmwareFixture(),
    ).banks.single.payload;
    for (final records in [
      [(address: 0x200001, payload: payload)],
      [
        (address: 0x200000, payload: payload),
        (address: 0x200000, payload: payload),
      ],
      [
        (address: 0x200000, payload: payload),
        (address: 0x400000, payload: Uint8List(1)),
      ],
      [
        (address: 0x200000, payload: payload),
        (address: 0x210000, payload: Uint8List(65537)),
      ],
    ]) {
      expect(
        () => FirmwareImage.decode(firmwareRecords(records)),
        throwsFormatException,
      );
    }
    expect(
      () => FirmwareImage.decode(
        firmwareRecords([
          (address: 0x200000, payload: payload),
        ], endMarker: false),
      ),
      throwsFormatException,
    );
    expect(
      () => FirmwareImage.decode(encodeFirmwareFixture(Uint8List(17))),
      throwsFormatException,
    );
    final truncated = ByteData(8)
      ..setUint32(0, 0x200000, Endian.little)
      ..setUint32(4, 65536, Endian.little);
    expect(
      () => FirmwareImage.decode(
        encodeFirmwareFixture(
          Uint8List.fromList([
            ...truncated.buffer.asUint8List(),
            ...List.filled(8, 0),
          ]),
        ),
      ),
      throwsFormatException,
    );
  });

  test('rejects BIOS, collection and wrong-target application banks', () {
    final sewing = FirmwareImage.decode(firmwareFixture()).banks.single.payload;
    final module = FirmwareImage.decode(
      firmwareFixture(module: true),
    ).banks.single.payload;
    for (final records in [
      [
        (address: 0, payload: Uint8List(32)),
        (address: 0x200000, payload: sewing),
      ],
      [(address: 0x280000, payload: Uint8List(512))],
      [
        (address: 0x200000, payload: module),
        (address: 0x280000, payload: Uint8List(512)),
      ],
    ]) {
      expect(
        () => FirmwareImage.decode(firmwareRecords(records)),
        throwsFormatException,
      );
    }
    expect(
      FirmwareImage.decode(firmwareFixture(module: true)).target,
      SessionMode.embroideryModule,
    );
  });

  for (final module in [false, true]) {
    test('full ${module ? "module" : "sewing"} snapshot preserves every candidate bank', () {
      final target = module
          ? SessionMode.embroideryModule
          : SessionMode.sewingMachine;
      final numbers = [
        for (var bank = 0x20; bank <= (module ? 0x27 : 0x3F); bank++) bank,
        if (!module) for (var bank = 0x50; bank <= 0x5F; bank++) bank,
      ];
      final payloads = [
        for (final _ in numbers) Uint8List(65536)..fillRange(0, 65536, 255),
      ];
      payloads.first.setAll(
        0x100,
        '${module ? "SRMV" : "NMMV"}02.00\u0000French\u0000'.codeUnits,
      );
      payloads.last[65535] = 0;
      if (!module) payloads[numbers.indexOf(0x57)][0xFF80] = 0xB4;
      final image = FirmwareImage.snapshot(target: target, payloads: payloads);
      final encoded = image.encode();
      expect(image.isSnapshot, isTrue);
      expect(image.banks.map((bank) => bank.number), numbers);
      expect(encoded.length, module ? 524360 : 3146120);
      expect(
        encoded,
        firmwareRecords([
          for (var i = 0; i < numbers.length; i++)
            (address: numbers[i] << 16, payload: payloads[i]),
        ]),
      );
      final decoded = FirmwareImage.decode(encoded);
      expect(decoded.isSnapshot, isTrue);
      for (var i = 0; i < numbers.length; i++) {
        expect(decoded.banks[i].payload, payloads[i]);
      }
      // The snapshot owns its bytes, rather than aliasing the read buffers.
      payloads.first[0] = 0;
      expect(image.banks.first.payload[0], 255);
    });
  }

  test('extra sewing banks require the entire full-bank snapshot layout', () {
    final payload = FirmwareImage.decode(firmwareFixture()).banks.single.payload;
    for (final extra in [0x580000, 0x5F0000, 0x600000]) {
      expect(
        () => FirmwareImage.decode(
          firmwareRecords([
            (address: 0x200000, payload: payload),
            (address: extra, payload: Uint8List(65536)),
          ]),
        ),
        throwsFormatException,
      );
    }
    expect(
      () => FirmwareImage.snapshot(
        target: SessionMode.sewingMachine,
        payloads: [Uint8List(65536)],
      ),
      throwsFormatException,
    );
    final partial = [for (var i = 0; i < 8; i++) Uint8List(65536)];
    partial.last = Uint8List(65535);
    expect(
      () => FirmwareImage.snapshot(
        target: SessionMode.embroideryModule,
        payloads: partial,
      ),
      throwsFormatException,
    );
  });
}
