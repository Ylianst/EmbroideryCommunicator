import 'dart:typed_data';

import 'package:embroidery_communicator/domain/lettering/document.dart';
import 'package:embroidery_communicator/services/letter_fonts.dart';
import 'package:flutter/painting.dart';

/// Every letter a block, 800 by 700 of the em, but for those in [lacks].
/// Flutter's own test font, which the editor then has, draws a square of 1000.
class BlockFonts extends LetterFonts {
  BlockFonts() : super(find: () async => const []);

  final lacks = <String>{};

  @override
  List<String> get families => const ['Arial', 'Space Grotesk'];

  @override
  Future<void> load() async {}

  @override
  Future<void> prepareBundled() async {}

  @override
  bool has(String family) => families.contains(family);

  @override
  String previewFamily(String family) => family;

  @override
  TextStyle textStyle(CharStyle style) =>
      TextStyle(fontFamily: style.family, fontSize: style.size);

  @override
  Future<bool> prepare(Document document) async => false;

  @override
  Future<LetterOutlines> outlines(
    CharStyle style,
    Set<String> characters, {
    bool vertical = false,
  }) async => LetterOutlines(
    {
      for (final c in characters)
        if (!lacks.contains(c))
          c: Float64List.fromList([
            0, 100, 0, 1, 900, 0, 1, 900, 700, 1, 100, 700, 4, //
          ]),
    },
    -100,
    50,
  );
}
