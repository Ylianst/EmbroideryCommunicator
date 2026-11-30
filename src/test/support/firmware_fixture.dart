import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

Uint8List firmwarePackageFixture({bool legacy = false, bool missing = false}) {
  final archive = Archive();
  void add(String name, List<int> bytes) =>
      archive.addFile(ArchiveFile('vendor/nested/$name', bytes.length, bytes));
  void text(String name, String value) => add(name, utf8.encode(value));
  text(
    'UpdateBE.ini',
    '[languages]\n"English" "English.ini"\n'
        '[embroidery]\n"" "Embroid.ini"\n'
        '[pattern]\n"Patterns" "Card.ini"\n',
  );
  text(
    'English.ini',
    legacy
        ? '"test.BE" "NMMV04.04 Eng"\n'
        : '"other.BE" "NMMV04.04 Eng" "185"\n'
              '"test.BE" "NMMV04.04 Eng" "180"\n'
              '"test.BE" "NMMV04.04 Eng" "170"\n'
              '"test.BE" "NMMV04.04 Eng" "165"\n',
  );
  text('Embroid.ini', '"srm.BE" "SRMV04.04"');
  if (!missing) add('test.BE', firmwareFixture());
  final different = Uint8List.fromList(List.generate(0x112, (i) => i & 255))
    ..setRange(0x100, 0x112, 'NMMV04.04\u0000English\u0000'.codeUnits);
  different[0] = 1;
  add('other.BE', firmwareRecords([(address: 0x200000, payload: different)]));
  add('srm.BE', firmwareFixture(module: true));
  add('Card.BE', [1, 2, 3]);
  add('updater.exe', [1, 2, 3]);
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

Uint8List firmwareFixture({bool module = false, int length = 0x112}) {
  final payload = Uint8List.fromList(List.generate(length, (i) => i & 255));
  payload.setRange(
    0x100,
    0x112,
    '${module ? "SRMV" : "NMMV"}04.04\u0000English\u0000'.codeUnits,
  );
  return firmwareRecords([(address: 0x200000, payload: payload)]);
}

Uint8List firmwareRecords(
  List<({int address, Uint8List payload})> records, {
  bool endMarker = true,
}) {
  final plain = BytesBuilder();
  for (final record in records) {
    final header = ByteData(8)
      ..setUint32(0, record.address, Endian.little)
      ..setUint32(4, record.payload.length, Endian.little);
    plain
      ..add(header.buffer.asUint8List())
      ..add(record.payload);
  }
  if (endMarker) plain.add(Uint8List(8));
  return encodeFirmwareFixture(plain.toBytes());
}

Uint8List encodeFirmwareFixture(Uint8List plain) {
  final n = plain.length;
  final a = n % 255;
  final b = (n >> 8) % 255;
  final List<int> state;
  if (n <= 4095) {
    state = [
      0x42,
      0x45,
      a ^ 0xC5,
      0xB3,
      a ^ 0x76,
      ((a ^ 13) * 4) & 255,
      ((a * 16) ^ 0x73) & 255,
      ((a * 32) ^ 0xD5) & 255,
    ];
  } else if (n <= 16383) {
    state = [
      0x42,
      0x45,
      a ^ b ^ 0x98,
      0x24,
      b ^ 0xEA,
      a ^ 0x56,
      ((a * 64) ^ 0x30) & 255,
      ((a * 2) ^ 0xC9) & 255,
    ];
  } else if (n <= 53247) {
    state = [
      0x42,
      0x45,
      b ^ 0x49,
      0xD1,
      b ^ 0x4C,
      a ^ 0xF3,
      a ^ 0x27,
      ((a * 2) ^ 0xC9) & 255,
    ];
  } else {
    state = [
      0x42,
      0x45,
      a ^ b ^ 0x98,
      0x38,
      b ^ 0x6A,
      a ^ 0x11,
      a ^ 0x89,
      a ^ 0x52,
    ];
  }
  for (var i = 0; i < 8; i++) {
    state[i] ^= i * 8;
  }
  var index = (n ~/ 2) % 8;
  final encoded = Uint8List(n);
  for (var i = 0; i < n; i++) {
    encoded[i] =
        plain[i] ^
        state[(index + 2) % 8] ^
        state[(index + 7) % 8] ^
        state[(index + 1) % 8];
    state[index] = encoded[i];
    index = (index + 5) % 8;
  }
  return encoded;
}
