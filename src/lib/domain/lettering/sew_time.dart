import 'dart:math' as math;

import 'planner.dart';

/// When each stitch of a design is made, in seconds from the start, at a
/// steady [perMinute] stitches a minute. It is an estimate: machines slow
/// down for long stitches, and the time to cut threads by hand is not in it.
class SewTime {
  SewTime(List<Stitch> stitches, this.perMinute)
    : _at = List.filled(stitches.length, 0) {
    for (var i = 1; i < stitches.length; i++) {
      _at[i] = _at[i - 1] + (stitches[i].jump ? perJump : 60 / perMinute);
    }
  }

  /// A usual speed for a home machine, in stitches a minute.
  static const int usualSpeed = 600;

  /// A guess at what a jump takes: stop, move the hoop and start again.
  static const double perJump = 1;

  final int perMinute;
  final List<double> _at;

  double get total => _at.isEmpty ? 0 : _at.last;

  /// When stitch [i] is made.
  double when(int i) => _at.isEmpty ? 0 : _at[i.clamp(0, _at.length - 1)];

  /// How many stitches have been made after [seconds].
  int madeBy(double seconds) {
    var low = 0, high = _at.length;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      if (_at[middle] <= seconds) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return low;
  }
}

/// 75 as 1:15, and an hour and five seconds as 1:00:05.
String clock(double seconds) {
  final s = math.max(0, seconds.round());
  String two(int v) => '$v'.padLeft(2, '0');
  final minutes = s ~/ 60;
  return minutes < 60
      ? '$minutes:${two(s % 60)}'
      : '${minutes ~/ 60}:${two(minutes % 60)}:${two(s % 60)}';
}
