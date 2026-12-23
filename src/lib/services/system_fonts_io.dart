import 'dart:io';

import 'package:flutter/foundation.dart';

import '../domain/fonts/font_file.dart';
import 'system_fonts.dart';

/// Every font installed on this computer whose letters can be sewn. There can
/// be a thousand files to look into, so it is done in the background.
Future<List<SystemFace>> findSystemFonts() => compute(_find, _folders());

Future<Uint8List> readSystemFont(String path) => File(path).readAsBytes();

List<String> _folders() {
  final env = Platform.environment;
  if (Platform.isMacOS) {
    // The app's own home is inside a container.
    final home = (env['HOME'] ?? '').split('/Library/Containers/').first;
    return ['/System/Library/Fonts', '/Library/Fonts', '$home/Library/Fonts'];
  }
  if (Platform.isWindows) {
    return [
      '${env['WINDIR'] ?? r'C:\Windows'}\\Fonts',
      '${env['LOCALAPPDATA']}\\Microsoft\\Windows\\Fonts',
    ];
  }
  final home = env['HOME'] ?? '';
  return [
    '/usr/share/fonts',
    '/usr/local/share/fonts',
    '$home/.local/share/fonts',
    '$home/.fonts',
  ];
}

const _extensions = {'ttf', 'otf', 'ttc', 'otc'};

List<SystemFace> _find(List<String> folders) {
  final out = <SystemFace>[];
  void look(Directory folder, int depth) {
    final List<FileSystemEntity> inside;
    try {
      inside = folder.listSync();
    } on FileSystemException {
      return; // not there, or not ours to see
    }
    for (final entry in inside) {
      if (entry is Directory) {
        if (depth < 6) look(entry, depth + 1);
      } else if (entry is File &&
          _extensions.contains(entry.path.split('.').last.toLowerCase())) {
        for (final face in _facesIn(entry)) {
          out.add((path: entry.path, face: face));
        }
      }
    }
  }

  for (final folder in folders) {
    look(Directory(folder), 0);
  }
  return out;
}

List<FontFace> _facesIn(File file) {
  RandomAccessFile? open;
  try {
    final data = open = file.openSync();
    return fontFaces((offset, length) {
      data.setPositionSync(offset);
      final bytes = data.readSync(length);
      if (bytes.length < length) throw RangeError('past the end');
      return bytes;
    });
  } on FileSystemException {
    return const [];
  } finally {
    open?.closeSync();
  }
}
