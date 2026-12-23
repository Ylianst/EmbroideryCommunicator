import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/lettering/lettering_hoop.dart';
import '../../domain/lettering/planner.dart';
import '../../domain/lettering/sew_time.dart';
import '../../l10n/app_localizations.dart';
import '../../state/remote_embroidery.dart';
import 'hoop_painting.dart';

/// What to do with the stitches made.
enum StitchUse { save, send }

/// The stitches made, drawn, with what they come to, a way to watch them being
/// sewn, and what can be done with them, which is the answer. With a [hoop],
/// it is drawn round them, and they are said not to fit if they don't.
/// [perMinute] is the speed of the machine, and [onPerMinute] hears of a change
/// to it.
Future<StitchUse?> showPreview(
  BuildContext context,
  List<Stitch> stitches, {
  LetteringHoop? hoop,
  int perMinute = SewTime.usualSpeed,
  ValueChanged<int>? onPerMinute,
}) => showDialog<StitchUse>(
  context: context,
  builder: (context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      insetPadding: const EdgeInsets.all(24),
      title: Text(l10n.textStitches),
      content: SizedBox(
        width: 720,
        height: 540,
        child: StitchPreview(
          stitches: stitches,
          hoop: hoop,
          perMinute: perMinute,
          onPerMinute: onPerMinute,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.close),
        ),
        OutlinedButton.icon(
          icon: const Icon(Icons.save_alt),
          label: Text(l10n.remoteSaveAs),
          onPressed: () => Navigator.pop(context, StitchUse.save),
        ),
        Consumer(
          builder: (context, ref, _) {
            final sewing = ref.watch(
              remoteEmbroideryProvider.select((s) => s.sewing),
            );
            return Tooltip(
              message: sewing ? l10n.textSendSewing : l10n.textSendHint,
              child: FilledButton.icon(
                icon: const Icon(Icons.send),
                label: Text(l10n.textSend),
                onPressed: sewing
                    ? null
                    : () => Navigator.pop(context, StitchUse.send),
              ),
            );
          },
        ),
      ],
    );
  },
);

/// What is wrong with sewing a design [width] by [height] mm in [hoop], or
/// null if it fits.
String? hoopProblem(
  AppLocalizations l10n,
  LetteringHoop? hoop,
  double width,
  double height,
) => switch (hoop?.problemWith(width, height)) {
  null => null,
  (:final wide, :final tall, :final turnedFits) => [
    if (wide > 0) l10n.textTooWide(formatMm(wide)),
    if (tall > 0) l10n.textTooTall(formatMm(tall)),
    if (turnedFits) l10n.textFitsTurned,
  ].join(', '),
};

/// The design, all of it at first, and the controls to watch it being sewn.
class StitchPreview extends StatefulWidget {
  const StitchPreview({
    super.key,
    required this.stitches,
    this.hoop,
    this.perMinute = SewTime.usualSpeed,
    this.onPerMinute,
  });

  /// The speeds a machine can be said to have.
  static const List<int> machineSpeeds = [400, 500, 600, 700, 800, 1000];

  final List<Stitch> stitches;
  final LetteringHoop? hoop;
  final int perMinute;
  final ValueChanged<int>? onPerMinute;

  @override
  State<StitchPreview> createState() => _StitchPreviewState();
}

class _StitchPreviewState extends State<StitchPreview>
    with SingleTickerProviderStateMixin {
  /// How many times faster than the machine it can be played.
  static const _rates = [1, 10, 30, 100];

  late final Ticker _ticker = createTicker(_tick);
  late SewTime _time = SewTime(
    widget.stitches,
    StitchPreview.machineSpeeds.contains(widget.perMinute)
        ? widget.perMinute
        : SewTime.usualSpeed,
  );

  /// How far the sewing has got, in seconds of the machine's time.
  late final ValueNotifier<double> _now = ValueNotifier(_time.total);
  int _rate = 30;
  Duration _lastTick = Duration.zero;

  @override
  void dispose() {
    _ticker.dispose();
    _now.dispose();
    super.dispose();
  }

  void _tick(Duration elapsed) {
    final seconds =
        (elapsed - _lastTick).inMicroseconds / Duration.microsecondsPerSecond;
    _lastTick = elapsed;
    _now.value = math.min(_time.total, _now.value + seconds * _rate);
    if (_now.value >= _time.total) setState(_ticker.stop);
  }

  void _playOrPause() => setState(() {
    if (_ticker.isActive) {
      _ticker.stop();
      return;
    }
    if (_now.value >= _time.total) _now.value = 0;
    _lastTick = Duration.zero;
    _ticker.start();
  });

  void _setPerMinute(int perMinute) {
    // The same stitch, at the time it is made at the new speed.
    final made = _time.madeBy(_now.value);
    setState(() => _time = SewTime(widget.stitches, perMinute));
    _now.value = _time.when(made - 1);
    widget.onPerMinute?.call(perMinute);
  }

  /// In a window too low for the drawing and all the controls, they scroll.
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, room) => SingleChildScrollView(
      child: SizedBox(
        height: math.max(420, room.maxHeight),
        child: _contents(context),
      ),
    ),
  );

  Widget _contents(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final stitches = widget.stitches;
    final box = _Box.of(stitches);
    final jumps = math.max(0, stitches.where((s) => s.jump).length - 1);
    String mm(double units) => (units / 10).toStringAsFixed(1);
    final text = Theme.of(context).textTheme;
    final problem = hoopProblem(
      l10n,
      widget.hoop,
      box.width / 10,
      box.height / 10,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l10n.textSummary(
            mm(box.width),
            mm(box.height),
            '${stitches.length}',
            '$jumps',
          ),
        ),
        if (problem != null) ...[
          const SizedBox(height: 4),
          Text(
            problem,
            key: const Key('hoop problem'),
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ],
        const SizedBox(height: 4),
        Text(
          l10n.textSewingTime(clock(_time.total)),
          key: const Key('sewing time'),
        ),
        const SizedBox(height: 12),
        Expanded(
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Colors.white,
              border: Border.all(color: Theme.of(context).dividerColor),
            ),
            child: RepaintBoundary(
              child: CustomPaint(
                painter: StitchPainter(
                  stitches,
                  _time,
                  _now,
                  hoop: widget.hoop,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        ValueListenableBuilder(
          valueListenable: _now,
          builder: (context, now, _) => Row(
            children: [
              IconButton.filledTonal(
                key: const Key('play'),
                tooltip: _ticker.isActive ? l10n.remotePause : l10n.textPlay,
                icon: Icon(_ticker.isActive ? Icons.pause : Icons.play_arrow),
                onPressed: _time.total > 0 ? _playOrPause : null,
              ),
              Expanded(
                child: Slider(
                  key: const Key('position'),
                  max: math.max(_time.total, 1),
                  value: now,
                  label: clock(now),
                  onChanged: _time.total > 0 ? (v) => _now.value = v : null,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 24,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ValueListenableBuilder(
              valueListenable: _now,
              builder: (context, now, _) => Text(
                '${l10n.textPosition('${_time.madeBy(now)}', '${stitches.length}')}   ${clock(now)} / ${clock(_time.total)}',
                key: const Key('progress'),
                style: text.bodySmall?.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(l10n.textPlayAt, style: text.bodySmall),
                SegmentedButton<int>(
                  key: const Key('rate'),
                  showSelectedIcon: false,
                  style: const ButtonStyle(
                    visualDensity: VisualDensity.compact,
                  ),
                  segments: [
                    for (final r in _rates)
                      ButtonSegment(value: r, label: Text('$r×')),
                  ],
                  selected: {_rate},
                  onSelectionChanged: (s) => setState(() => _rate = s.first),
                ),
              ],
            ),
            Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(l10n.textMachineSpeed, style: text.bodySmall),
                DropdownButton<int>(
                  key: const Key('machine speed'),
                  value: _time.perMinute,
                  isDense: true,
                  style: text.bodyMedium,
                  items: [
                    for (final s in StitchPreview.machineSpeeds)
                      DropdownMenuItem(
                        value: s,
                        child: Text(l10n.textPerMinute('$s')),
                      ),
                  ],
                  onChanged: (s) {
                    if (s != null) _setPerMinute(s);
                  },
                ),
              ],
            ),
          ],
        ),
      ],
    );
  }
}

/// What the stitches cover.
class _Box {
  _Box(this.left, this.top, this.width, this.height);

  factory _Box.of(List<Stitch> stitches) {
    if (stitches.isEmpty) return _Box(0, 0, 0, 0);
    var left = double.infinity, top = double.infinity;
    var right = -double.infinity, bottom = -double.infinity;
    for (final s in stitches) {
      left = math.min(left, s.x);
      right = math.max(right, s.x);
      top = math.min(top, s.y);
      bottom = math.max(bottom, s.y);
    }
    return _Box(left, top, right - left, bottom - top);
  }

  final double left, top, width, height;
}

/// The stitches made by [now] in black, with those to come in light grey and
/// the needle in blue; jumps as thin red lines. The [hoop] is round the middle
/// of the design, where the files put it.
class StitchPainter extends CustomPainter {
  StitchPainter(this.stitches, this.time, this.now, {this.hoop})
    : super(repaint: now);

  final List<Stitch> stitches;
  final SewTime time;
  final ValueNotifier<double> now;
  final LetteringHoop? hoop;

  // For the size last painted: where each stitch is, all of them as a line,
  // and those made so far, which is added to from one frame to the next.
  Size? _size;
  List<Offset> _points = const [];
  double _scale = 1;
  Path _whole = Path(), _made = Path(), _madeJumps = Path();
  int _madeCount = 0;

  void _place(Size size) {
    _size = size;
    final box = _Box.of(stitches);
    const margin = 16.0;
    _scale = math.max(
      0,
      math.min(
        (size.width - 2 * margin) /
            math.max(1, math.max(box.width, (hoop?.width ?? 0) * 10)),
        (size.height - 2 * margin) /
            math.max(1, math.max(box.height, (hoop?.height ?? 0) * 10)),
      ),
    );
    final dx = (size.width - box.width * _scale) / 2;
    final dy = (size.height - box.height * _scale) / 2;
    _points = [
      for (final s in stitches)
        Offset(dx + (s.x - box.left) * _scale, dy + (s.y - box.top) * _scale),
    ];
    _whole = Path();
    _add(0, stitches.length, _whole, null);
    _restart();
  }

  void _restart() {
    _made = Path();
    _madeJumps = Path();
    _madeCount = 0;
  }

  void _add(int from, int to, Path sewn, Path? jumps) {
    for (var i = from; i < to; i++) {
      final p = _points[i];
      if (i == 0 || stitches[i].jump) {
        if (i > 0) {
          jumps
            ?..moveTo(_points[i - 1].dx, _points[i - 1].dy)
            ..lineTo(p.dx, p.dy);
        }
        sewn.moveTo(p.dx, p.dy);
      } else {
        sewn.lineTo(p.dx, p.dy);
      }
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (stitches.isEmpty) return;
    if (size != _size) _place(size);
    final hoop = this.hoop;
    if (hoop != null) {
      final field = Size(hoop.width, hoop.height) * (10 * _scale);
      final middle = size.center(Offset.zero);
      paintHoop(
        canvas,
        Offset.zero & size,
        Rect.fromCenter(
          center: middle,
          width: field.width,
          height: field.height,
        ),
      );
    }
    final count = time.madeBy(now.value);
    if (count < _madeCount) _restart();
    _add(_madeCount, count, _made, _madeJumps);
    _madeCount = count;

    final thread = Paint()
      ..color = Colors.black
      ..strokeWidth = math.max(0.4, math.min(1.2, _scale * 1.5))
      ..style = PaintingStyle.stroke;
    final jump = Paint()
      ..color = Colors.red.withValues(alpha: 0.5)
      ..strokeWidth = 0.5
      ..style = PaintingStyle.stroke;
    final toCome = Paint()
      ..color = const Color(0xFFDDDDDD)
      ..strokeWidth = thread.strokeWidth
      ..style = PaintingStyle.stroke;
    if (count < stitches.length) canvas.drawPath(_whole, toCome);
    canvas.drawPath(_madeJumps, jump);
    canvas.drawPath(_made, thread);
    if (count > 0 && count < stitches.length) {
      canvas.drawCircle(_points[count - 1], 4, Paint()..color = Colors.blue);
    }
  }

  @override
  bool shouldRepaint(StitchPainter old) =>
      old.stitches != stitches || old.time != time || old.hoop != hoop;
}
