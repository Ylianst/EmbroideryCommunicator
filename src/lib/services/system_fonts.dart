import '../domain/fonts/font_file.dart';

export 'system_fonts_stub.dart' if (dart.library.io) 'system_fonts_io.dart';

/// A font in a file on this computer.
typedef SystemFace = ({String path, FontFace face});
