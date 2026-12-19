import '../../domain/sewing/sewing_design.dart';
import 'xystitch_block.dart';
import 'xystitch_link.dart';

/// How far a job has got. [thread] counts from 1.
typedef SewingProgress = ({int thread, int threads, int sewn, int total});

/// The commands that sew [stitches], as full as the blocks allow: V5.02 pauses
/// between blocks, so there should be few. [first] goes in front.
Iterable<({List<List<int>> commands, int stitches})> threadBlocks(
  List<NeedlePoint> stitches, {
  List<List<int>> first = const [],
}) sync* {
  const room = Xystitch.maxBlock - 4;
  const perStitch = 6;
  var commands = [...first];
  var size = first.fold(0, (n, c) => n + c.length);
  var count = 0;
  for (final p in stitches) {
    if (size + perStitch > room) {
      yield (commands: commands, stitches: count);
      commands = [];
      size = count = 0;
    }
    commands
      ..add(Xystitch.moveTo(p.x.round(), p.y.round()))
      ..add(const [Xystitch.stitch]);
    size += perStitch;
    count++;
  }
  if (commands.isNotEmpty) yield (commands: commands, stitches: count);
}

/// Sews [design], which must already be placed in the hoop. The machine has to
/// be free and is left free.
///
/// The machine asks for each thread with a status, and waits until somebody
/// has changed it and held its reverse button down.
///
/// Returns false if [stopRequested] ended it early. The machine stops sewing at
/// once, except that V5.02 sews the block it has.
///
/// While [pauseRequested] says so the machine stands still, and [onPaused] is
/// called once it does. To go on, somebody has to hold the button down again.
/// [onStarted] is told whether the machine can do that.
Future<bool> sewDesign(
  XystitchLink link,
  SewingDesign design, {
  int speedPercent = 50,
  void Function(SewingProgress progress)? onProgress,
  bool Function()? stopRequested,
  void Function({required bool canPause})? onStarted,
  bool Function()? pauseRequested,
  void Function()? onPaused,
}) async {
  final threads = design.threads;
  final total = design.stitchCount;

  // How far the job is once so many blocks are carried out.
  final marks = <SewingProgress>[
    (thread: 1, threads: threads.length, sewn: 0, total: total),
  ];
  link
    ..onFinished = ((blocks) => onProgress?.call(marks[blocks]))
    ..pauseRequested = pauseRequested
    ..onPaused = onPaused;

  Future<bool> put(int thread, int stitches, List<List<int>> commands) {
    marks.add((
      thread: thread,
      threads: threads.length,
      sewn: marks.last.sewn + stitches,
      total: total,
    ));
    return link.put(commands, stop: stopRequested);
  }

  Future<bool> sewAll() async {
    for (final (i, thread) in threads.indexed) {
      if (!await put(i + 1, 0, [
        [Xystitch.stop, i + 1, threads.length],
      ])) {
        return false;
      }
      final speed = [
        if (i == 0) [Xystitch.setSpeed, speedPercent],
      ];
      final blocks = threadBlocks(thread, first: speed).toList();
      for (final (n, block) in blocks.indexed) {
        // With the last of them sewn it is the next thread's turn.
        final last = n == blocks.length - 1 && i + 1 < threads.length;
        if (!await put(i + (last ? 2 : 1), block.stitches, block.commands)) {
          return false;
        }
      }
    }
    marks.add(marks.last); // for `finish`
    // V5.02 has nothing left to stop by then.
    return link.finish(stop: link.takesAhead ? stopRequested : null);
  }

  Future<void> leave() => link.takesAhead ? link.halt() : link.finish();

  try {
    final hoop = await link.start();
    if (hoop != null && !design.fits(hoop.width, hoop.height)) {
      throw XystitchException(
        XystitchFailure.doesNotFit,
        '${hoop.width / 10} × ${hoop.height / 10}',
      );
    }
    onStarted?.call(canPause: link.canPause);
    onProgress?.call(marks.first);
    if (await sewAll()) return true;
  } catch (_) {
    if (link.inSession) {
      // Hand the machine back. What went wrong first is what to report.
      try {
        await leave();
      } on XystitchException {
        // It may be out of reach; "menu" on its screen ends the session too.
      }
    }
    rethrow;
  }
  await leave();
  return false;
}
