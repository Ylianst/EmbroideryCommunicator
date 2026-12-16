import '../../domain/sewing/sewing_design.dart';
import 'xystitch_block.dart';
import 'xystitch_link.dart';

/// How far a job has got. [thread] counts from 1.
typedef SewingProgress = ({int thread, int threads, int sewn, int total});

/// The commands that sew [stitches], as full as the blocks allow: the machine
/// pauses between blocks, so there should be few. [first] goes in front.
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
/// Returns false if [stopRequested] ended it early. That is looked at between
/// blocks: a block cannot be interrupted from this end.
Future<bool> sewDesign(
  XystitchLink link,
  SewingDesign design, {
  int speedPercent = 50,
  void Function(SewingProgress progress)? onProgress,
  bool Function()? stopRequested,
}) async {
  final threads = design.threads;
  final total = design.stitchCount;
  var sewn = 0;
  var complete = false;
  bool stopping() => stopRequested?.call() ?? false;

  try {
    final hoop = await link.start();
    if (hoop != null && !design.fits(hoop.width, hoop.height)) {
      throw XystitchException(
        XystitchFailure.doesNotFit,
        '${hoop.width / 10} × ${hoop.height / 10}',
      );
    }
    sewing:
    for (final (i, thread) in threads.indexed) {
      void report() => onProgress?.call((
        thread: i + 1,
        threads: threads.length,
        sewn: sewn,
        total: total,
      ));
      if (stopping()) break;
      report();
      await link.run([
        [Xystitch.stop, i + 1, threads.length],
      ]);
      final speed = [
        if (i == 0) [Xystitch.setSpeed, speedPercent],
      ];
      for (final block in threadBlocks(thread, first: speed)) {
        if (stopping()) break sewing;
        await link.run(block.commands);
        sewn += block.stitches;
        report();
      }
    }
    complete = sewn == total;
  } catch (_) {
    if (link.inSession) {
      // Hand the machine back. What went wrong first is what to report.
      try {
        await link.finish();
      } on XystitchException {
        // It may be out of reach; "menu" on its screen ends the session too.
      }
    }
    rethrow;
  }
  await link.finish();
  return complete;
}
