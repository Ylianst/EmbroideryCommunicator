import 'dart:io';

import 'package:embroidery_communicator/domain/models/enums.dart';
import 'package:embroidery_communicator/domain/models/firmware_package.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/firmware_fixture.dart';

void main() {
  test(
    'nested package groups model mappings and excludes non-firmware files',
    () {
      final candidates = FirmwarePackage.decode(firmwarePackageFixture());
      expect(candidates.length, 3);
      final shared = candidates.singleWhere(
        (c) => c.filename.endsWith('/test.BE'),
      );
      expect(shared.models, ['165', '170', '180']);
      expect(shared.language, 'English');
      expect(shared.image.version, 'NMMV04.04');
      expect(
        candidates
            .singleWhere((c) => c.image.target == SessionMode.embroideryModule)
            .modelLabel,
        'Embroidery module',
      );
    },
  );

  test('legacy mappings do not invent model compatibility', () {
    final candidates = FirmwarePackage.decode(
      firmwarePackageFixture(legacy: true),
    );
    expect(
      candidates.singleWhere((c) => c.language != null).modelLabel,
      'Model not specified',
    );
  });

  test('a missing mapped image is a load error, not a partial catalog', () {
    expect(
      () => FirmwarePackage.decode(firmwarePackageFixture(missing: true)),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('missing'),
        ),
      ),
    );
  });

  for (final version in ['3.02', '4.04']) {
    final file = File('..\\Firmware_V${version}_artista_165-185.zip');
    test('supplied V$version ZIP has the complete firmware catalog', () {
      final candidates = FirmwarePackage.decode(file.readAsBytesSync());
      expect(candidates.length, version == '3.02' ? 15 : 30);
      expect(
        candidates
            .where((c) => c.image.target == SessionMode.embroideryModule)
            .length,
        1,
      );
      final english = candidates.where((c) => c.language == 'English').toList();
      expect(english.length, version == '3.02' ? 1 : 2);
      expect(english.every((c) => c.image.version == 'NMMV0$version'), isTrue);
      if (version == '4.04') {
        expect(
          english.map((c) => c.models),
          containsAll([
            ['165', '170', '180'],
            ['185'],
          ]),
        );
        expect(candidates.singleWhere((c) => c.language == 'Persian').models, [
          '185',
        ]);
      }
    }, skip: file.existsSync() ? false : 'Optional vendor ZIP is not present');
  }
}
