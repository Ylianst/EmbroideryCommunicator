import 'dart:typed_data';

import 'enums.dart';

class FirmwareBank {
  FirmwareBank._(this.address, this.payload);

  final int address;
  final Uint8List payload;

  int get number => address >> 16;
  int get transferLength => (payload.length + 255) & ~255;

  Uint8List paddedData() => Uint8List(0x10000)
    ..fillRange(0, 0x10000, 0xFF)
    ..setRange(0, payload.length, payload);
}

/// Decoded .BE application image or full candidate-bank snapshot.
class FirmwareImage {
  FirmwareImage._(this.banks, this.target, this.version, this.language);

  final List<FirmwareBank> banks;
  final SessionMode target;
  final String version;
  final String? language;

  int get payloadBytes =>
      banks.fold(0, (total, bank) => total + bank.payload.length);
  int get transferBytes =>
      banks.fold(0, (total, bank) => total + bank.transferLength);

  bool get isSnapshot => _isSnapshotLayout(banks, target);

  static List<int> candidateBankNumbers(SessionMode target) =>
      List.unmodifiable(
        target == SessionMode.sewingMachine
            ? [
                for (var bank = 0x20; bank <= 0x3F; bank++) bank,
                for (var bank = 0x50; bank <= 0x5F; bank++) bank,
              ]
            : [for (var bank = 0x20; bank <= 0x27; bank++) bank],
      );

  static FirmwareImage snapshot({
    required SessionMode target,
    required List<Uint8List> payloads,
  }) {
    final numbers = candidateBankNumbers(target);
    if (payloads.length != numbers.length ||
        payloads.any((payload) => payload.length != 0x10000)) {
      throw const FormatException(
        'Snapshot requires every candidate bank at its full 64 KiB length',
      );
    }
    final banks = [
      for (var i = 0; i < numbers.length; i++)
        FirmwareBank._(numbers[i] << 16, payloads[i]),
    ];
    final image = _parse(_records(banks));
    if (image.target != target) {
      throw const FormatException(
        'Snapshot identity does not match the selected target',
      );
    }
    return image;
  }

  Uint8List encode() => _transform(_records(banks), encode: true);

  static FirmwareImage decode(Uint8List encoded) {
    if (encoded.length < 16 || encoded.length > 0x1000808) {
      throw const FormatException('Invalid firmware file size');
    }
    return _parse(_transform(encoded));
  }

  static Uint8List _records(List<FirmwareBank> banks) {
    final builder = BytesBuilder();
    for (final bank in banks) {
      final header = ByteData(8)
        ..setUint32(0, bank.address, Endian.little)
        ..setUint32(4, bank.payload.length, Endian.little);
      builder
        ..add(header.buffer.asUint8List())
        ..add(bank.payload);
    }
    builder.add(Uint8List(8));
    return builder.toBytes();
  }

  static bool _isSnapshotLayout(List<FirmwareBank> banks, SessionMode target) {
    final numbers = candidateBankNumbers(target);
    if (banks.length != numbers.length) return false;
    for (var i = 0; i < banks.length; i++) {
      if (banks[i].number != numbers[i] ||
          banks[i].payload.length != 0x10000) {
        return false;
      }
    }
    return true;
  }

  static FirmwareImage _parse(Uint8List decoded) {
    final headers = ByteData.sublistView(decoded);
    final banks = <FirmwareBank>[];
    final seen = <int>{};
    var offset = 0;
    var terminated = false;
    while (offset + 8 <= decoded.length) {
      final address = headers.getUint32(offset, Endian.little);
      final length = headers.getUint32(offset + 4, Endian.little);
      offset += 8;
      if (address == 0 && length == 0) {
        if (offset != decoded.length) {
          throw const FormatException('Data after firmware end marker');
        }
        terminated = true;
        break;
      }
      if (address > 0xFF0000 ||
          (address & 0xFFFF) != 0 ||
          (address >= 0x400000 && address < 0x480000) ||
          length == 0 ||
          length > 0x10000 ||
          offset + length > decoded.length ||
          !seen.add(address)) {
        throw const FormatException(
          'Invalid or duplicate firmware bank record',
        );
      }
      banks.add(
        FirmwareBank._(
          address,
          Uint8List.sublistView(
            decoded,
            offset,
            offset + length,
          ).asUnmodifiableView(),
        ),
      );
      offset += length;
    }
    if (!terminated || banks.isEmpty) {
      throw const FormatException('Missing firmware records or end marker');
    }
    banks.sort((a, b) => a.address.compareTo(b.address));
    if (banks.first.address != 0x200000 ||
        banks.first.payload.length <= 0x100) {
      throw const FormatException(
        'Image has no application identity at 0x200100',
      );
    }
    final identity = banks.first.payload;
    final version = _stringAt(identity, 0x100).trim();
    if (!RegExp(r'^(NMMV|SRMV)\d{2}\.\d{2}$').hasMatch(version)) {
      throw const FormatException(
        'Not an NMMV sewing or SRMV module firmware image',
      );
    }
    final target = version.startsWith('NMMV')
        ? SessionMode.sewingMachine
        : SessionMode.embroideryModule;
    final snapshot = _isSnapshotLayout(banks, target);
    for (final bank in banks) {
      final allowed = target == SessionMode.sewingMachine
          ? (bank.number >= 0x20 && bank.number <= 0x3F) ||
                (bank.number >= 0x50 && bank.number <= 0x57)
          : bank.number >= 0x20 && bank.number <= 0x27;
      if (!allowed && !snapshot) {
        throw const FormatException(
          'Image contains non-application banks; BIOS and pattern images are not supported',
        );
      }
    }
    final language = target == SessionMode.sewingMachine
        ? _stringAt(identity, identity.indexOf(0, 0x100) + 1).trim()
        : null;
    return FirmwareImage._(List.unmodifiable(banks), target, version, language);
  }

  static String _stringAt(Uint8List bytes, int start) {
    final end = bytes.indexOf(0, start);
    if (end < start || end - start > 64) {
      throw const FormatException('Invalid firmware identity string');
    }
    return String.fromCharCodes(bytes.sublist(start, end));
  }

  static Uint8List _transform(Uint8List input, {bool encode = false}) {
    final n = input.length;
    final lo = n % 255;
    final hi = (n >> 8) % 255;
    final k = Uint8List(8)..setRange(0, 2, [0x42, 0x45]);
    if (n <= 0x0FFF) {
      k[4] = lo ^ 0x76;
      k[2] = k[4] ^ 0xB3;
      k[3] = 0xB3;
      k[5] = (lo ^ 0x0D) << 2;
      k[6] = (lo << 4) ^ 0x73;
      k[7] = (lo << 5) ^ 0xD5;
    } else if (n <= 0x3FFF) {
      k[3] = 0x24;
      k[4] = hi ^ 0xEA;
      k[5] = lo ^ 0x56;
      k[6] = (lo << 6) ^ 0x30;
      k[7] = (lo << 1) ^ 0xC9;
      k[2] = k[4] ^ k[5] ^ k[3];
    } else if (n <= 0xCFFF) {
      k[3] = 0xD1;
      k[4] = hi ^ 0x4C;
      k[5] = lo ^ 0xF3;
      k[6] = lo ^ 0x27;
      k[7] = (lo << 1) ^ 0xC9;
      k[2] = k[4] ^ k[5] ^ k[6] ^ k[3];
    } else {
      k[3] = 0x38;
      k[4] = hi ^ 0x6A;
      k[5] = lo ^ 0x11;
      k[6] = lo ^ 0x89;
      k[7] = lo ^ 0x52;
      k[2] = k[4] ^ k[5] ^ k[6] ^ k[7] ^ k[3];
    }
    for (var i = 0; i < 8; i++) {
      k[i] ^= i << 3;
    }
    var cursor = (n >> 1) & 7;
    final decoded = Uint8List(n);
    for (var i = 0; i < n; i++) {
      final b = input[i];
      decoded[i] =
          b ^ k[(cursor + 2) & 7] ^ k[(cursor - 1) & 7] ^ k[(cursor + 1) & 7];
      k[cursor] = encode ? decoded[i] : b;
      cursor = (cursor - 3) & 7;
    }
    return decoded;
  }
}
