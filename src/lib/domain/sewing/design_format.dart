import 'dart:typed_data';

import 'design_reader.dart';
import 'design_writer.dart';
import 'sewing_design.dart';

/// The kinds of file a design can be read from and saved as. The names are the
/// file name extensions.
enum DesignFormat {
  pes(readPesDesign, writePesDesign),
  exp(readExpDesign, writeExpDesign),
  dst(readDstDesign, writeDstDesign),
  jef(readJefDesign, writeJefDesign),
  vp3(readVp3Design, writeVp3Design),
  xxx(readXxxDesign, writeXxxDesign);

  const DesignFormat(this.read, this.write);

  /// Throws a [DesignFormatException] if the file is something else.
  final SewingDesign Function(Uint8List data, String name) read;
  final Uint8List Function(SewingDesign design) write;

  String get label => name.toUpperCase();

  /// The format a file called [fileName] is in, in capitals or not.
  static DesignFormat? of(String fileName) {
    final dot = fileName.lastIndexOf('.');
    return dot < 0
        ? null
        : values.asNameMap()[fileName.substring(dot + 1).toLowerCase()];
  }

  /// [fileName] without the extension of any of the formats.
  static String strip(String fileName) => of(fileName) == null
      ? fileName
      : fileName.substring(0, fileName.lastIndexOf('.'));

  /// [fileName] with this format's extension, instead of another's if it has
  /// one.
  String nameFor(String fileName) =>
      of(fileName) == this ? fileName : '${strip(fileName)}.$name';
}
