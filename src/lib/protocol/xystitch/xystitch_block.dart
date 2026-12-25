import 'dart:typed_data';

/// The blocks and commands of the xystitch protocol, version 1: sewing stitch
/// by stitch on an artista 180 with the V5.02 application or later.
class Xystitch {
  const Xystitch._();

  // Commands. The low four bits are the number of parameter bytes.
  static const int start = 0x10;
  static const int stitch = 0x20;
  static const int moveXY = 0x34;
  static const int setSpeed = 0x41;
  static const int stop = 0x52;
  static const int finish = 0x60;

  /// Ends the session without sewing the rest. From V5.03, and alone in its
  /// block.
  static const int halt = 0x70;

  /// Stand still after the stitch being made, and sew on. From V5.05, alone in
  /// their blocks, and answered with a status.
  static const int pause = 0x80;
  static const int resume = 0x90;

  /// In a pause: forget what is still to be sewn and take the hoop to a point,
  /// with the needle up. Answered with a status. [where] asks how many stitches
  /// have been sewn since `start` or the last [seek]. From V5.06, alone in
  /// their blocks.
  static const int seek = 0xA4;
  static const int where = 0xB0;

  /// Up to 255 stitches packed together, alone in their block. From V5.08. The
  /// low four bits count only the byte that says how many: the rest is as long
  /// as the block. See `packedBlocks`.
  static const int stitches = 0xC1;

  // Replies.
  static const int done = 0x04;
  static const int received = 0x06;
  static const int nack = 0x15;
  static const int status = 0x53;
  static const int whereabouts = 0x57;

  static const int nackCommand = 3;
  static const int nackParameter = 4;
  static const int nackBusy = 7;
  static const int statusWaiting = 0;
  static const int statusAborted = 1;
  static const int statusPausing = 2;
  static const int statusPaused = 3;
  static const int statusResumed = 4;
  static const int statusMoving = 5;

  /// How the status begins that says the presser foot is up. The protocol has
  /// no other sign of it.
  static const String footUp = 'Lower the foot';

  /// The same for the needle being down when the hoop is to be moved.
  static const String needleDown = 'Turn the handwheel';

  static const int maxBlock = 255;
  static const int maxReply = 68;

  /// `stop` counts threads in one byte, and the machine shows two digits.
  static const int maxThreads = 99;

  /// CRC-16/CCITT-FALSE.
  static int crc(List<int> data, [int? length]) {
    var crc = 0xFFFF;
    final end = length ?? data.length;
    for (var i = 0; i < end; i++) {
      crc ^= data[i] << 8;
      for (var bit = 0; bit < 8; bit++) {
        crc = (crc & 0x8000 != 0 ? crc << 1 ^ 0x1021 : crc << 1) & 0xFFFF;
      }
    }
    return crc;
  }

  /// [commands] as one block. None at all is the enquiry.
  static Uint8List block(List<List<int>> commands) {
    final length = commands.fold(4, (n, c) => n + c.length);
    if (length > maxBlock) throw ArgumentError('Block too long: $length');
    final out = Uint8List(length)
      ..[0] = commands.length
      ..[1] = length;
    var at = 2;
    for (final command in commands) {
      out.setAll(at, command);
      at += command.length;
    }
    final sum = crc(out, length - 2);
    return out
      ..[length - 2] = sum >> 8
      ..[length - 1] = sum & 0xFF;
  }

  static List<int> moveTo(int x, int y) => _to(moveXY, x, y);

  static List<int> seekTo(int x, int y) => _to(seek, x, y);

  static List<int> _to(int command, int x, int y) => [
    command,
    x >> 8 & 0xFF,
    x & 0xFF,
    y >> 8 & 0xFF,
    y & 0xFF,
  ];
}
