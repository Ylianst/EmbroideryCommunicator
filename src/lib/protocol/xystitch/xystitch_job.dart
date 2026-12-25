import 'dart:math' as math;

import '../../domain/sewing/sewing_design.dart';
import 'xystitch_block.dart';
import 'xystitch_link.dart';
import 'xystitch_packing.dart';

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

/// What somebody can ask of a job while it runs, and what they are told.
///
/// Stitches count from 1, through all the threads of the design.
class JobControl {
  /// To end the job early. The machine stops sewing at once, except that V5.02
  /// sews the block it has.
  final bool Function()? stopRequested;

  /// While this says so the machine stands still. To go on, somebody has to
  /// hold the button down again.
  final bool Function()? pauseRequested;

  /// In a pause, the stitch to move the hoop to and to go on from, or null to
  /// go on where it stopped. It counts until [onResumed].
  final int? Function()? stitchRequested;

  /// The session is open. Says what the machine's firmware can do.
  final void Function({required bool canPause, required bool canSeek})?
  onStarted;

  /// The machine has come to rest, having sewn so many stitches, or null if it
  /// cannot say.
  final void Function(int? sewn)? onPaused;

  /// The hoop stands where this stitch is made.
  final void Function(int stitch)? onMoved;

  /// The pause is over.
  final void Function()? onResumed;

  const JobControl({
    this.stopRequested,
    this.pauseRequested,
    this.stitchRequested,
    this.onStarted,
    this.onPaused,
    this.onMoved,
    this.onResumed,
  });
}

/// Sews [design], which must already be placed in the hoop. The machine has to
/// be free and is left free.
///
/// The machine asks for each thread with a status, and waits until somebody
/// has changed it and held its reverse button down.
///
/// Returns false if [control] ended it early.
///
/// With [startPaused] the first thing is a pause, in which the stitch to start
/// from is chosen.
Future<bool> sewDesign(
  XystitchLink link,
  SewingDesign design, {
  int speedPercent = 50,
  bool startPaused = false,
  void Function(SewingProgress progress)? onProgress,
  JobControl control = const JobControl(),
}) async {
  final threads = design.threads;
  final total = design.stitchCount;

  // How far the job is with that many stitches sewn. With the last of a thread
  // sewn it is the next thread's turn.
  SewingProgress progress(int sewn) => (
    thread: math.min(design.threadAt(sewn), threads.length - 1) + 1,
    threads: threads.length,
    sewn: sewn,
    total: total,
  );

  // How many are sewn once so many blocks are carried out.
  final marks = <int, int>{};

  // The stitches before this one are over with, and the machine counts from it.
  var from = 0;
  // The thread on the machine, if it is sure to be. Once the machine has asked
  // for another it may have been changed or not.
  int? loaded;
  // The stitch the hoop was moved to in this pause.
  int? movedTo;
  // Where the needle is once everything sent is sewn, and at `start` the middle.
  var at = (0, 0);

  bool stopping() => control.stopRequested?.call() ?? false;
  bool toMove() {
    final wanted = control.stitchRequested?.call();
    return wanted != null && wanted != movedTo;
  }

  // The machine counts both blocks and stitches, and what it says of the one
  // can be older than what it has said of the other.
  var told = 0;
  void tell(int sewn) {
    if (sewn < told) return;
    told = sewn;
    onProgress?.call(progress(sewn));
  }

  link
    ..onFinished = ((blocks) {
      if (marks[blocks] case final sewn?) tell(sewn);
    })
    ..onSewn = ((sewn) => tell(math.min(from + sewn, total)))
    // Not to go on before the hoop has been where it was last sent.
    ..pauseRequested = (() =>
        (control.pauseRequested?.call() ?? false) || link.canSeek && toMove())
    ..onPaused = ((sewn) {
      if (sewn != null) {
        final next = design.threadAt(from + sewn);
        final last = sewn > 0 ? design.threadAt(from + sewn - 1) : null;
        loaded = last == next ? last : null;
      }
      control.onPaused?.call(sewn == null ? null : from + sewn);
    })
    ..onResumed = control.onResumed;

  // What ends sending for now: there is nothing to send, or something else.
  bool interrupted() => stopping() || link.canSeek && link.paused && toMove();

  var sewn = 0; // with everything sent up to now
  Future<bool> put(int stitches, List<List<int>> commands) async {
    marks[link.taken + 1] = sewn + stitches;
    if (!await link.put(commands, stop: interrupted)) return false;
    sewn += stitches;
    return true;
  }

  // Everything from stitch [from] on, counting from 0.
  Future<bool> sewRest() async {
    sewn = from;
    final first = design.threadAt(from);
    var before = design.stitchesBefore(first);
    for (var i = first; i < threads.length; i++) {
      final thread = threads[i].sublist(math.max(0, from - before));
      before += threads[i].length;
      if ((i > first || loaded != i) &&
          !await put(0, [
            [Xystitch.stop, i + 1, threads.length],
          ])) {
        return false;
      }
      final speed = [
        if (i == first) [Xystitch.setSpeed, speedPercent],
      ];
      // Packed stitches are alone in their blocks.
      if (link.canPack && speed.isNotEmpty && !await put(0, speed)) {
        return false;
      }
      final blocks = link.canPack
          ? packedBlocks(thread, from: at)
          : threadBlocks(thread, first: speed);
      for (final block in blocks) {
        if (!await put(block.stitches, block.commands)) return false;
      }
      at = (thread.last.x.round(), thread.last.y.round());
    }
    marks[link.taken + 1] = total; // for `finish`
    // V5.02 has nothing left to stop by then.
    return link.finish(stop: link.takesAhead ? interrupted : null);
  }

  // The hoop taken wherever it is wanted until the pause is over. Returns false
  // if the job is to end instead.
  Future<bool> choose() async {
    while (!stopping()) {
      if (link.paused && toMove()) {
        final wanted = control.stitchRequested!()!;
        final stitch = wanted.clamp(1, total);
        final p = design.stitchAt(stitch - 1);
        if (!await link.seek(p.x.round(), p.y.round(), stop: stopping)) break;
        from = stitch - 1;
        at = (p.x.round(), p.y.round());
        movedTo = wanted;
        control.onMoved?.call(stitch);
        continue;
      }
      var over = false;
      link.onResumed = () {
        over = true;
        movedTo = null;
        control.onResumed?.call();
      };
      await link.listen(() => over || stopping() || link.paused && toMove());
      link.onResumed = control.onResumed;
      if (over) return true;
    }
    return false;
  }

  Future<bool> sewAll() async {
    var paused = startPaused;
    do {
      if (paused) {
        if (!await choose()) return false;
        // Which thread is wanted has to be known before it is sewn with.
        told = from;
        onProgress?.call(progress(from));
      }
      paused = true;
    } while (!await sewRest());
    return true;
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
    if (startPaused && !link.canSeek) {
      throw const XystitchException(XystitchFailure.cannotSeek);
    }
    control.onStarted?.call(canPause: link.canPause, canSeek: link.canSeek);
    onProgress?.call(progress(0));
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
