import 'dart:typed_data';

import 'system_fonts.dart';

/// A browser doesn't say where the computer's fonts are.
Future<List<SystemFace>> findSystemFonts() async => const [];

Future<Uint8List> readSystemFont(String path) =>
    throw UnsupportedError('fonts on this computer');
