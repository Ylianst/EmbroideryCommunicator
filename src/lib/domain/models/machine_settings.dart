import 'dart:typed_data';

/// The motor speed of the sewing machine's setup menu: the top speed the
/// foot control reaches.
///
/// The setting is a big-endian word in the machine's settings block in flash
/// at [address]. Beside it, at [ceilingAddress], is the most it may be, which
/// is also the full speed of the motor and what the machine's Reset puts
/// back: 880 on the machines seen so far. The machine's screen moves it in
/// tens, from 100 up to the ceiling, and reads it every time it works out how
/// fast to run, so a change takes effect at once.
abstract final class MotorSpeed {
  static const int address = 0x57FF94;
  static const int ceilingAddress = 0x57FF8A;
  static const int minimum = 100;
  static const int step = 10;

  /// The ceiling taken when the machine's own is not one it could run with.
  static const int usualCeiling = 880;

  /// The first byte of a read that holds both words, and [SewingLimits].
  static const int readAddress = ceilingAddress;
  static const int readLength =
      SewingLimits.fullSpeedAddress + 1 - ceilingAddress;

  /// The ceiling a read starting at [readAddress] holds.
  static int ceilingFrom(Uint8List bytes) {
    final c = _word(bytes, 0);
    return c >= minimum && c <= 0x3FF ? c : usualCeiling;
  }

  /// The setting a read starting at [readAddress] holds, kept within what
  /// the machine's screen allows.
  static int valueFrom(Uint8List bytes, int ceiling) =>
      storedFrom(bytes).clamp(minimum, ceiling);

  /// The word a read starting at [readAddress] holds, as it is.
  static int storedFrom(Uint8List bytes) => _word(bytes, address - readAddress);

  static int _word(Uint8List b, int at) => b[at] << 8 | b[at + 1];

  /// One step slower, as the machine's left arrow does; null at the bottom.
  static int? slower(int value) =>
      value >= minimum + step ? value - step : null;

  /// One step faster, as the machine's right arrow does; null at the top.
  static int? faster(int value, int ceiling) =>
      value <= ceiling - step ? value + step : null;

  /// The two bytes of [value], in the order to write them so that the word
  /// in between is never more than the larger of [from] and [value]: the
  /// machine may read it at any moment.
  static List<(int address, int byte)> writes(int from, int value) {
    final high = (address, value >> 8);
    final low = (address + 1, value & 0xFF);
    final highFirst = (value & 0xFF00) | (from & 0xFF);
    final lowFirst = (from & 0xFF00) | (value & 0xFF);
    return highFirst <= lowFirst ? [high, low] : [low, high];
  }
}

/// The things the machine can beep for, in the order of its beeper screen.
/// The hoop's guard times, new in the V5.07 sewing machine firmware.
///
/// In embroidery each stitch goes: the needle comes out of the cloth, the
/// hoop is sent off, the hoop stops, and the needle goes back in. The machine
/// has no timer for the two gaps: it sends the hoop the moment the needle is
/// clear, and holds the motor speed down so that the needle cannot be back
/// before the hoop has stopped. These two bytes of the settings block make
/// the gaps longer by a number of milliseconds, for designs that pull or
/// break needles. Nought is how the machine has always sewn, and is as short
/// as they go. The motor runs slower to make room for them.
///
/// The firmware reads them at every stitch. A blank byte reads H'FF, and the
/// firmware takes anything over [most] as nought.
abstract final class HoopGuard {
  /// More time from the needle coming out to the hoop being sent off.
  static const int beforeAddress = 0x57FF96;

  /// More time from the hoop stopping to the needle going back in.
  static const int afterAddress = 0x57FF97;

  static const int most = 50;
  static const int step = 5;

  static const int readAddress = beforeAddress;
  static const int readLength = 2;

  /// The milliseconds a byte of the settings block stands for.
  static int fromByte(int byte) => byte > most ? 0 : byte;

  static int? less(int value) => value >= step ? value - step : null;
  static int? more(int value) => value + step <= most ? value + step : null;

  /// Whether firmware [version], such as `NMMV05.07`, has the guard times.
  static bool supportedBy(String version) => _isV5(version, 7);
}

/// Whether firmware [version] is V5.[minor] or later.
bool _isV5(String version, int minor) {
  final match = RegExp(r'^NMMV(\d{2})\.(\d{2})$').firstMatch(version.trim());
  if (match == null) return false;
  final major = int.parse(match[1]!);
  return major > 5 || (major == 5 && int.parse(match[2]!) >= minor);
}

/// Two limits for embroidery sent from this program, new in the V5.09 sewing
/// machine firmware, for designs that break the thread.
///
/// The motor speed makes every stitch slower by the same share. [capAddress]
/// is a cap instead: the most speed a stitch gets, in percent of what the
/// shortest ones would, which leaves the slower ones alone.
///
/// The hoop is moved by the embroidery module, which has two speeds for it,
/// full and half. The machine has always used half for moves over 12 mm, with
/// the needle kept up and the thread let go. [fullSpeedAddress] is how many
/// millimetres a move may be, along x or y, and still go at full speed.
///
/// A blank byte reads H'FF, and the firmware takes anything out of bounds as
/// [noCap] and [usualFullSpeed].
abstract final class SewingLimits {
  static const int capAddress = 0x57FF98;
  static const int leastCap = 30;
  static const int noCap = 100;
  static const int capStep = 5;

  static const int fullSpeedAddress = 0x57FF99;
  static const int leastFullSpeed = 2;
  static const int usualFullSpeed = 12;

  static int capFromByte(int byte) =>
      byte >= leastCap && byte <= noCap ? byte : noCap;
  static int fullSpeedFromByte(int byte) =>
      byte >= leastFullSpeed && byte <= usualFullSpeed ? byte : usualFullSpeed;

  static int? lowerCap(int value) =>
      value >= leastCap + capStep ? value - capStep : null;
  static int? higherCap(int value) =>
      value + capStep <= noCap ? value + capStep : null;
  static int? shorter(int value) => value > leastFullSpeed ? value - 1 : null;
  static int? longer(int value) => value < usualFullSpeed ? value + 1 : null;

  /// Whether [byte] is one that may be written to [address].
  static bool allows(int address, int byte) => address == capAddress
      ? byte >= leastCap && byte <= noCap
      : byte >= leastFullSpeed && byte <= usualFullSpeed;

  /// Whether firmware [version], such as `NMMV05.09`, has these limits.
  static bool supportedBy(String version) => _isV5(version, 9);
}

enum BeepEvent {
  stitchPattern,
  functions,
  feedDog,
  upperThread,
  lowerThread,
  sewingFoot,
  bobbinWinder,
  embroideryEnd,
}

/// The beeper, the sewing light and the start screen of the setup menu.
///
/// They sit together in the machine's settings block in flash, from
/// [address]: the start screen's byte, the light's, and then a pair of bytes
/// for each message the machine can beep for. The first of a pair says
/// whether it beeps and the second how many times, 1 to 3. The beeper
/// screen shows pairs 1 to 8, which are the [BeepEvent]s; pair 0 is left as
/// it is.
///
/// The beeper is read each time a message beeps, so a change takes effect at
/// once. The light and the start screen are read when the machine is
/// switched on.
class GeneralSettings {
  GeneralSettings(Uint8List bytes)
    : assert(bytes.length == length),
      _bytes = Uint8List.fromList(bytes);

  static const int address = 0x57EFC6;
  static const int length = 2 + 2 * 9;

  static const int _startScreen = 0;
  static const int _light = 1;
  static int _beep(BeepEvent e) => 2 + 2 * (e.index + 1);

  final Uint8List _bytes;

  /// The bytes as they would be written back.
  Uint8List get bytes => Uint8List.fromList(_bytes);

  bool get startScreen => _bytes[_startScreen] != 0;
  set startScreen(bool on) => _bytes[_startScreen] = on ? 1 : 0;

  bool get light => _bytes[_light] != 0;
  set light(bool on) => _bytes[_light] = on ? 1 : 0;

  bool beeps(BeepEvent e) => _bytes[_beep(e)] != 0;
  void setBeeps(BeepEvent e, bool on) => _bytes[_beep(e)] = on ? 1 : 0;

  /// How many times it beeps, 1 to 3. A count outside that, which the
  /// machine's screen would never write, is shown as 1.
  int count(BeepEvent e) {
    final n = _bytes[_beep(e) + 1];
    return n >= 1 && n <= 3 ? n : 1;
  }

  void setCount(BeepEvent e, int n) {
    assert(n >= 1 && n <= 3);
    _bytes[_beep(e) + 1] = n;
  }
}
