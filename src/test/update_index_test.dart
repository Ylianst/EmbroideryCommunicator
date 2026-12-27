import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:embroidery_communicator/services/update_index_io.dart';
import 'package:flutter_test/flutter_test.dart';

/// The release addresses for [platform] in the update list published for [abi].
List<String> releases(Abi abi, String platform) {
  final index =
      jsonDecode(File('../docs/${updateIndexFile(abi)}').readAsStringSync())
          as Map<String, dynamic>;
  return [
    for (final item in index['items'] as List)
      if ((item as Map)['platform'] == platform) item['release'] as String,
  ];
}

void main() {
  test('only Linux on ARM has an update list of its own', () {
    expect(updateIndexFile(Abi.linuxArm64), 'app-archive-linux-arm64.json');
    for (final abi in [
      Abi.linuxX64,
      Abi.windowsX64,
      Abi.macosArm64,
      Abi.macosX64,
    ]) {
      expect(updateIndexFile(abi), 'app-archive.json', reason: '$abi');
    }
  });

  test('the published lists offer each computer a build that runs on it', () {
    for (final (abi, platform, build) in [
      (Abi.linuxX64, 'linux', 'linux-x64'),
      (Abi.linuxArm64, 'linux', 'linux-arm64'),
      (Abi.windowsX64, 'windows', 'windows-x64'),
      (Abi.macosArm64, 'macos', 'macos'),
    ]) {
      final found = releases(abi, platform);
      expect(found, isNotEmpty, reason: '$abi');
      expect(found, everyElement(endsWith('/$build/release.json')));
    }
  });
}
