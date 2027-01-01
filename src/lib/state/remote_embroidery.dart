import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/sewing/density.dart';
import '../domain/sewing/design_format.dart';
import '../domain/sewing/design_reader.dart';
import '../domain/sewing/hoop.dart';
import '../domain/sewing/sewing_design.dart';
import '../l10n/app_localizations.dart';
import '../l10n/platform_localizations.dart';
import '../protocol/xystitch/xystitch_block.dart';
import '../protocol/xystitch/xystitch_job.dart';
import '../protocol/xystitch/xystitch_link.dart';
import 'session.dart';

/// A pattern in the hoop: a design as it was read, and where it was put.
class HoopPattern {
  /// Tells two patterns from the same file apart.
  final int id;
  final SewingDesign design;

  /// Clockwise, 0 to 359.
  final int degrees;

  /// In hundredths of a percent at the finest.
  final double percent;

  /// Whether the stitches are as close at this size as they were in the file,
  /// rather than moved apart or together with it.
  final bool densityFixed;

  /// Where its middle is from the middle of the hoop, in 0.1 mm: [x] to the
  /// right, [y] away from the person sewing.
  final int x;
  final int y;

  HoopPattern({
    required this.id,
    required this.design,
    this.degrees = 0,
    this.percent = 100,
    this.densityFixed = false,
    this.x = 0,
    this.y = 0,
  });

  String get name => design.name;

  /// [design] at its size with the stitches as close as they were. Turning and
  /// moving a pattern leave it as it is, so they pass it on.
  late SewingDesign _resized = resizeKeepingDensity(design, percent / 100);

  /// [design] turned, sized and moved: what is drawn and what is sewn.
  late final SewingDesign placed = densityFixed
      ? _resized.placed(degrees: degrees, x: x, y: y)
      : design.placed(degrees: degrees, percent: percent, x: x, y: y);

  bool fits(Hoop hoop) => placed.fits(hoop.width, hoop.height);

  HoopPattern _with({
    int? degrees,
    double? percent,
    bool? densityFixed,
    int? x,
    int? y,
  }) {
    final changed = HoopPattern(
      id: id,
      design: design,
      degrees: degrees ?? this.degrees,
      percent: percent ?? this.percent,
      densityFixed: densityFixed ?? this.densityFixed,
      x: x ?? this.x,
      y: y ?? this.y,
    );
    if (this.densityFixed && changed.percent == this.percent) {
      changed._resized = _resized;
    }
    return changed;
  }

  HoopPattern _recolored(List<ThreadColor> threads) {
    SewingDesign recolor(SewingDesign design) => design.recolored(
      colors: [for (final t in threads) t.number],
      threadNames: [for (final t in threads) t.name],
      shownColors: [for (final t in threads) t.shown],
    );
    final changed = HoopPattern(
      id: id,
      design: recolor(design),
      degrees: degrees,
      percent: percent,
      densityFixed: densityFixed,
      x: x,
      y: y,
    );
    if (densityFixed) changed._resized = recolor(_resized);
    return changed;
  }
}

/// A thread's number in Brother's palette, its own name, and the colour to
/// draw it in. Null is for what the file did not say and nobody chose.
typedef ThreadColor = ({int? number, String? name, Color? shown});

/// What the Remote Control Embroidery tab shows. It is kept here so that the
/// patterns and the job are still there after looking at another tab.
class RemoteEmbroideryState {
  /// In the order they are sewn.
  final List<HoopPattern> patterns;

  /// The [HoopPattern.id] of the one the buttons change. Null only when there
  /// are none.
  final int? selectedId;
  final Hoop hoop;

  /// What to draw the patterns on. It is in no file and not sent.
  final Color fabric;

  /// Whether the arrows move a pattern by a lot or by a little.
  final bool coarse;

  /// Whether everything in the hoop is sewn with one thread, the first, so
  /// that the machine does not stop for another.
  final bool oneColor;

  final bool sewing;
  final bool stopping;

  /// Whether the machine's firmware can pause, once a job has found out.
  final bool? canPause;

  /// Whether the machine is to stand still, which it may not do at once.
  final bool paused;

  /// Whether the firmware can go on from another stitch, once a job has found
  /// out.
  final bool? canSeek;

  /// In a pause, the stitch the needle is at, or the one it is on its way to.
  /// They count from 1 through everything in the hoop, in the order sewn. Null
  /// until the machine has come to rest.
  final int? stitch;
  final SewingProgress? progress;

  /// What the machine is waiting for, or how the last job ended.
  final String? message;
  final bool failed;

  const RemoteEmbroideryState({
    this.patterns = const [],
    this.selectedId,
    this.hoop = Hoop.large,
    this.fabric = const Color(0xFFFFFFFF),
    this.coarse = false,
    this.oneColor = false,
    this.sewing = false,
    this.stopping = false,
    this.canPause,
    this.paused = false,
    this.canSeek,
    this.stitch,
    this.progress,
    this.message,
    this.failed = false,
  });

  HoopPattern? get selected =>
      patterns.where((p) => p.id == selectedId).firstOrNull;

  /// The first pattern that is not all inside the hoop, if there is one.
  HoopPattern? get outside => patterns.where((p) => !p.fits(hoop)).firstOrNull;

  bool get fits => outside == null;

  /// All the patterns as one design, in the order they are sewn.
  SewingDesign get together =>
      oneColor ? _separateThreads.inOneColor() : _separateThreads;

  SewingDesign get _separateThreads => SewingDesign(
    {for (final p in patterns) DesignFormat.strip(p.name)}.join('+'),
    [for (final p in patterns) ...p.placed.threads],
    colors: [
      for (final p in patterns)
        // By its place in its own pattern, which is how it is drawn.
        for (var i = 0; i < p.placed.threads.length; i++) p.placed.colorOf(i),
    ],
    threadNames: [for (final p in patterns) ...p.placed.threadNames],
    shownColors: [for (final p in patterns) ...p.placed.shownColors],
  );

  /// What the files call the threads of [together], or null where they do
  /// not say.
  List<String?> get threadNames => _threads((p) => p.threadNames);

  /// The palette numbers the files give the threads of [together], or null
  /// where they do not.
  List<int?> get threadColors => _threads((p) => p.colors);

  List<T> _threads<T>(List<T> Function(SewingDesign) of) {
    final all = [for (final p in patterns) ...of(p.placed)];
    return oneColor ? all.take(1).toList() : all;
  }

  /// The pattern [stitch] is in, counted from 1 through all of them.
  HoopPattern? patternAt(int stitch) {
    var left = stitch;
    for (final p in patterns) {
      left -= p.placed.stitchCount;
      if (left <= 0) return p;
    }
    return patterns.lastOrNull;
  }

  /// The thread [stitch] is sewn with, counted from 0 as in [threadNames].
  int threadOf(int stitch) {
    if (oneColor) return 0;
    var thread = 0;
    var left = stitch;
    for (final p in patterns) {
      final placed = p.placed;
      if (left <= placed.stitchCount) {
        return thread + placed.threadAt(math.max(1, left) - 1);
      }
      left -= placed.stitchCount;
      thread += placed.threads.length;
    }
    return math.max(0, thread - 1);
  }

  /// Where the needle is while the job is paused, or on its way to.
  NeedlePoint? get needle {
    final stitch = this.stitch;
    if (!sewing || !paused || stitch == null) return null;
    var left = stitch;
    for (final p in patterns) {
      final placed = p.placed;
      if (left <= placed.stitchCount) return placed.stitchAt(left - 1);
      left -= placed.stitchCount;
    }
    return null;
  }

  /// The machine is waiting for its presser foot to be lowered. It does not
  /// say when that has been done, so this is true until it has begun to sew.
  bool get footUp =>
      sewing && !stopping && (message?.startsWith(Xystitch.footUp) ?? false);

  /// Whether another stitch to go on from can be chosen now.
  bool get canMoveStitch =>
      sewing && paused && !stopping && canSeek == true && stitch != null;

  /// Nothing about a job is kept, nor what was said about the last one.
  RemoteEmbroideryState _idle({
    List<HoopPattern>? patterns,
    int? selectedId,
    Hoop? hoop,
    Color? fabric,
    bool? coarse,
    bool? oneColor,
    String? message,
    bool failed = false,
  }) => RemoteEmbroideryState(
    patterns: patterns ?? this.patterns,
    selectedId: selectedId ?? this.selectedId,
    hoop: hoop ?? this.hoop,
    fabric: fabric ?? this.fabric,
    coarse: coarse ?? this.coarse,
    oneColor: oneColor ?? this.oneColor,
    message: message,
    failed: failed,
  );

  RemoteEmbroideryState _job({
    bool? stopping,
    bool? canPause,
    bool? paused,
    bool? canSeek,
    int? Function()? stitch,
    SewingProgress? progress,
    String? message,
  }) => RemoteEmbroideryState(
    patterns: patterns,
    // The pattern being looked at is the one selected.
    selectedId: switch (stitch?.call()) {
      final stitch? => patternAt(stitch)?.id,
      null => selectedId,
    },
    hoop: hoop,
    fabric: fabric,
    coarse: coarse,
    oneColor: oneColor,
    sewing: true,
    stopping: stopping ?? this.stopping,
    canPause: canPause ?? this.canPause,
    paused: paused ?? this.paused,
    canSeek: canSeek ?? this.canSeek,
    stitch: stitch == null ? this.stitch : stitch(),
    progress: progress ?? this.progress,
    message: message,
  );
}

final remoteEmbroideryProvider =
    NotifierProvider<RemoteEmbroideryNotifier, RemoteEmbroideryState>(
      RemoteEmbroideryNotifier.new,
    );

class RemoteEmbroideryNotifier extends Notifier<RemoteEmbroideryState> {
  /// How far down the buttons go, and what can be typed.
  static const minPercent = 10.0;
  static const minTypedPercent = 1.0;
  static const maxPercent = 400.0;

  /// How far the arrows move a pattern, in 0.1 mm.
  static const fineStep = 10;
  static const coarseStep = 100;

  int _nextId = 0;

  /// What is being sewn, and the stitch to go on from if one was chosen.
  SewingDesign? _design;
  int? _chosen;

  AppLocalizations get _l10n => resolveAppLocalizations(ref);

  @override
  RemoteEmbroideryState build() => const RemoteEmbroideryState();

  /// Adds the design in a file to the end of the list and selects it. What
  /// kind of file it is goes by its name. One that cannot be read leaves the
  /// patterns that are there alone.
  void addFile(Uint8List data, String name) {
    if (state.sewing) return;
    final format = DesignFormat.of(name);
    if (format == null) {
      state = state._idle(message: _l10n.remoteUnknownFile(name), failed: true);
      return;
    }
    try {
      addDesign(format.read(data, name));
    } on DesignFormatException catch (e) {
      state = state._idle(
        message: switch (e.error) {
          DesignError.notExp => _l10n.remoteNotExp(name),
          DesignError.notPes => _l10n.remoteNotPes(name),
          DesignError.notDst => _l10n.remoteNotDst(name),
          DesignError.notJef => _l10n.remoteNotJef(name),
          DesignError.notVp3 => _l10n.remoteNotVp3(name),
          DesignError.notXxx => _l10n.remoteNotXxx(name),
          DesignError.cutShort => _l10n.remoteCutShort(name),
          DesignError.noStitches => _l10n.remoteNoStitches(name),
        },
        failed: true,
      );
    }
  }

  /// Adds [design] to the end of the list and selects it, as if it had been
  /// saved and that file added.
  void addDesign(SewingDesign design) {
    if (state.sewing) return;
    final pattern = HoopPattern(id: _nextId++, design: design);
    state = state._idle(
      patterns: [...state.patterns, pattern],
      selectedId: pattern.id,
    );
  }

  void select(int id) {
    if (state.sewing || state.patterns.every((p) => p.id != id)) return;
    state = state._idle(selectedId: id);
  }

  /// Takes a pattern off the list. If it was the one selected, the one that
  /// comes into its place is selected instead.
  void remove(int id) {
    final at = state.patterns.indexWhere((p) => p.id == id);
    if (at < 0 || state.sewing) return;
    final left = [...state.patterns]..removeAt(at);
    state = RemoteEmbroideryState(
      patterns: left,
      selectedId: left.isEmpty
          ? null
          : id == state.selectedId
          ? left[math.min(at, left.length - 1)].id
          : state.selectedId,
      hoop: state.hoop,
      fabric: state.fabric,
      coarse: state.coarse,
      // It was about the patterns there were.
      oneColor: left.isNotEmpty && state.oneColor,
    );
  }

  /// Moves the pattern at [from] so that it ends up at [to].
  void reorder(int from, int to) {
    if (state.sewing) return;
    final patterns = [...state.patterns];
    patterns.insert(to, patterns.removeAt(from));
    state = state._idle(patterns: patterns);
  }

  void rotate(int clockwise) =>
      _change((p) => p._with(degrees: (p.degrees + clockwise) % 360));

  void resetSize() => _change((p) => p._with(percent: 100));

  /// Puts the selected pattern back as it was added: in the middle of the
  /// hoop, not turned, at 100%.
  void resetPlacement() =>
      _change((p) => p._with(degrees: 0, percent: 100, x: 0, y: 0));

  void resize(int change) => _change(
    (p) => p._with(
      percent: _hundredths(p.percent + change).clamp(
        // One that was typed may be smaller. It is not to grow from this.
        math.min(minPercent, p.percent),
        maxPercent,
      ),
    ),
  );

  /// Gives the selected pattern the size that was typed, if that is one.
  void setPercent(double percent) {
    if (percent < minTypedPercent || percent > maxPercent) return;
    final rounded = _hundredths(percent);
    if (rounded != state.selected?.percent) {
      _change((p) => p._with(percent: rounded));
    }
  }

  static double _hundredths(double value) => (value * 100).round() / 100;

  /// Puts stitches into the selected pattern or takes some out, so that they
  /// are as close at its size as at 100%, or goes back to moving them apart
  /// and together. It stays so when the size changes again.
  void toggleDensityFix() =>
      _change((p) => p._with(densityFixed: !p.densityFixed));

  /// Moves the selected pattern one step: [right] and [up] are -1, 0 or 1. Its
  /// middle stays inside the hoop, so that it cannot be lost.
  void move({int right = 0, int up = 0}) {
    final step = state.coarse ? coarseStep : fineStep;
    final hoop = state.hoop;
    int within(int value, int size) => value.clamp(-size ~/ 2, size ~/ 2);
    _change(
      (p) => p._with(
        x: within(p.x + right * step, hoop.width),
        y: within(p.y + up * step, hoop.height),
      ),
    );
  }

  void _change(HoopPattern Function(HoopPattern) change) {
    if (state.sewing || state.selected == null) return;
    state = state._idle(
      patterns: [
        for (final p in state.patterns)
          p.id == state.selectedId ? change(p) : p,
      ],
    );
  }

  /// Gives the threads of a pattern other colours, one for each of them.
  void recolor(int id, List<ThreadColor> threads) {
    if (state.sewing) return;
    state = state._idle(
      patterns: [
        for (final p in state.patterns) p.id == id ? p._recolored(threads) : p,
      ],
    );
  }

  void toggleCoarse() {
    if (!state.sewing) state = state._idle(coarse: !state.coarse);
  }

  /// Puts everything in the hoop into one colour, or back into its own. The
  /// patterns keep their colours either way.
  void toggleOneColor() {
    if (state.sewing || state.patterns.isEmpty) return;
    state = state._idle(oneColor: !state.oneColor);
  }

  void nextHoop() {
    if (!state.sewing) state = state._idle(hoop: state.hoop.next);
  }

  void setFabric(Color fabric) {
    if (!state.sewing) state = state._idle(fabric: fabric);
  }

  /// Ends the job, as soon as the machine's firmware can.
  void stop() {
    if (!state.sewing || state.stopping) return;
    state = state._job(stopping: true, message: _l10n.remoteStopping);
  }

  /// Has the machine stand still after the stitch it is making, or go on.
  void togglePause() {
    if (!state.sewing || state.stopping || state.canPause != true) return;
    final from = _chosen;
    state = state._job(
      paused: !state.paused,
      message: state.paused
          ? from == null
                ? _l10n.remoteUnpausing
                : _l10n.remoteGoingOnFrom(from)
          // It may not have gone on yet after the last one.
          : state.stitch == null
          ? _l10n.remotePausing
          : from == null
          ? _l10n.remotePausedChoose
          : _l10n.remotePausedAt(from),
    );
  }

  /// Takes the hoop to the stitch so many further on, or back.
  void moveStitch(int by) {
    if (state.stitch case final stitch?) goToStitch(stitch + by);
  }

  /// Takes the hoop to [stitch], or the nearest there is, to go on from there.
  void goToStitch(int stitch) {
    final design = _design;
    if (design == null || !state.canMoveStitch) return;
    final to = stitch.clamp(1, design.stitchCount);
    if (to == state.stitch) return;
    _chosen = to;
    state = state._job(stitch: () => to, message: _l10n.remoteMovingHoop);
  }

  /// Opens a session that begins paused, to choose the stitch to start from.
  Future<void> startFrom() => embroider(startPaused: true);

  Future<void> embroider({bool startPaused = false}) async {
    if (state.patterns.isEmpty || state.sewing || !state.fits) return;
    // One job, so that the machine counts the threads of them all.
    final design = state.together;
    if (design.threads.length > Xystitch.maxThreads) {
      state = state._idle(
        message: _l10n.remoteTooManyThreads(Xystitch.maxThreads),
        failed: true,
      );
      return;
    }
    _design = design;
    // The hoop goes to the first stitch, until another is chosen.
    _chosen = startPaused ? 1 : null;
    state = state._idle()._job(
      paused: startPaused,
      message: _l10n.remotePreparing,
    );
    String message;
    var failed = true;
    try {
      final complete = await ref
          .read(machineSessionProvider.notifier)
          .sew(
            design,
            startPaused: startPaused,
            control: JobControl(
              stopRequested: () => !ref.mounted || state.stopping,
              onStarted: ({required canPause, required canSeek}) {
                if (!ref.mounted) return;
                state = state._job(
                  canPause: canPause,
                  canSeek: canSeek,
                  message: state.message,
                );
              },
              pauseRequested: () => ref.mounted && state.paused,
              stitchRequested: () => _chosen,
              onPaused: (sewn) {
                if (!ref.mounted) return;
                final progress = state.progress;
                state = state._job(
                  stitch: () =>
                      sewn == null ? null : _chosen ?? math.max(1, sewn),
                  progress: sewn == null || progress == null
                      ? null
                      : (
                          thread: progress.thread,
                          threads: progress.threads,
                          sewn: sewn,
                          total: progress.total,
                        ),
                  message: state.stopping || !state.paused || _chosen != null
                      ? state.message
                      : sewn == null
                      ? _l10n.remotePaused
                      : _l10n.remotePausedChoose,
                );
              },
              onMoved: (stitch) {
                if (!ref.mounted ||
                    state.stopping ||
                    !state.paused ||
                    stitch != _chosen) {
                  return;
                }
                state = state._job(message: _l10n.remotePausedAt(stitch));
              },
              onResumed: () {
                _chosen = null;
                if (!ref.mounted) return;
                state = state._job(stitch: () => null, message: state.message);
              },
            ),
            onWaiting: (text) {
              if (!ref.mounted) return;
              // What to press is still worth knowing once Stop was pressed,
              // but not instead of what that leaves to do. After a pause the
              // machine says it again.
              if (state.stopping ||
                  state.paused && !text.startsWith(Xystitch.needleDown)) {
                return;
              }
              state = state._job(message: text);
            },
            onProgress: (progress) {
              if (!ref.mounted) return;
              state = state._job(
                progress: progress,
                message: state.stopping || state.paused ? state.message : null,
              );
            },
          );
      if (!ref.mounted) return;
      final done = state.progress;
      message = complete
          ? _l10n.remoteFinished(design.stitchCount)
          : _l10n.remoteStopped(done?.sewn ?? 0, design.stitchCount);
      failed = false;
    } on XystitchException catch (e) {
      if (!ref.mounted) return;
      message = switch (e.failure) {
        XystitchFailure.noAnswer => _l10n.remoteNoAnswer,
        XystitchFailure.notSupported => _l10n.remoteNotSupported,
        XystitchFailure.lost => _l10n.remoteLost,
        XystitchFailure.refused => _l10n.remoteRefused(e.detail),
        // The machine's own words, as the protocol asks.
        XystitchFailure.aborted => _l10n.remoteAborted(e.detail),
        XystitchFailure.doesNotFit => _l10n.remoteFittedHoopTooSmall(e.detail),
        XystitchFailure.cannotSeek => _l10n.remoteCannotSeek,
      };
    } catch (_) {
      if (!ref.mounted) return;
      message = _l10n.remoteLost;
    }
    state = state._idle(message: message, failed: failed);
  }
}
