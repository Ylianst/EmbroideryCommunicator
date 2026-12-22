import 'package:intl/intl.dart';

/// The upper thread tension of the sewing machine's setup menu.
///
/// It is one byte in the machine's settings block in flash, from 0 to 16 with
/// 8 in the middle, and the machine shows it as -2 to +2 in quarters. It is
/// added to the tension of every stitch, so + is more tension. The machine
/// takes anything over 16 to be 8.
abstract final class UpperTension {
  static const int address = 0x57FF8F;
  static const int middle = 8;
  static const int max = 16;

  /// What the machine makes of a byte read from [address].
  static int fromByte(int byte) => byte > max ? middle : byte;

  /// As the machine's scale has it: `+0.75`, `0`, `−1.5`.
  static String shown(int value, String locale) {
    final steps = value - middle;
    final number = NumberFormat('0.##', locale).format(steps.abs() / 4);
    return steps > 0
        ? '+$number'
        : steps < 0
        ? '−$number'
        : number;
  }
}
