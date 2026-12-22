import 'dart:async';
import 'dart:math' as math;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../domain/sewing/design_format.dart';
import '../../domain/sewing/hoop.dart';
import '../../domain/sewing/sewing_design.dart';
import '../../l10n/app_localizations.dart';
import '../../state/remote_embroidery.dart';
import '../../state/session.dart';
import '../save_design.dart';
import 'color_picker_dialog.dart';
import 'hoop_painter.dart';
import 'thread_colors_dialog.dart';

/// Opens designs from this computer, places them in a hoop, and has the machine
/// sew them stitch by stitch with the xystitch protocol.
class RemoteEmbroideryTab extends ConsumerWidget {
  const RemoteEmbroideryTab({super.key});

  Future<void> _addFile(RemoteEmbroideryNotifier notifier) async {
    const formats = DesignFormat.values;
    final file = await openFile(
      acceptedTypeGroups: [
        XTypeGroup(
          label: [for (final f in formats) f.label].join(', '),
          // Some systems tell capitals from small letters here.
          extensions: [
            for (final f in formats) ...[f.name, f.name.toUpperCase()],
          ],
        ),
      ],
    );
    if (file == null) return;
    notifier.addFile(await file.readAsBytes(), file.name);
  }

  Future<void> _pickFabric(
    BuildContext context,
    Color fabric,
    RemoteEmbroideryNotifier notifier,
  ) async {
    final color = await showFabricPickerDialog(context, fabric);
    if (color != null) notifier.setFabric(color);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final remote = ref.watch(remoteEmbroideryProvider);
    final notifier = ref.read(remoteEmbroideryProvider.notifier);
    final (connected, busy) = ref.watch(
      machineSessionProvider.select((s) => (s.isConnected, s.busy)),
    );
    final canSew = ref.read(machineSessionProvider.notifier).canSew;
    final editable = remote.selected != null && !remote.sewing;
    final canStart = editable && remote.fits && canSew && !busy;
    final densityFixed = remote.selected?.densityFixed ?? false;
    final step = remote.coarse ? '1 cm' : '1 mm';

    final String? notice;
    var bad = remote.failed;
    if (remote.message != null) {
      notice = remote.message;
    } else if (remote.outside case final outside?) {
      notice = l10n.remoteOutside(outside.name);
      bad = true;
    } else if (connected && !canSew) {
      notice = l10n.remoteNeedsSerial;
    } else {
      notice = null;
    }

    // Three to a row down the left, so that the hoop can have the height.
    // The arrows point the way they go from the middle of the first three.
    final tools = <Widget>[
      _SquareButton.blank,
      _SquareButton(
        icon: Icons.arrow_upward,
        caption: step,
        tooltip: l10n.remoteUp,
        onPressed: editable ? () => notifier.move(up: 1) : null,
      ),
      _SquareButton.blank,
      _SquareButton(
        icon: Icons.arrow_back,
        caption: step,
        tooltip: l10n.remoteLeft,
        onPressed: editable ? () => notifier.move(right: -1) : null,
      ),
      _SquareButton.blank,
      _SquareButton(
        icon: Icons.arrow_forward,
        caption: step,
        tooltip: l10n.remoteRight,
        onPressed: editable ? () => notifier.move(right: 1) : null,
      ),
      _SquareButton.blank,
      _SquareButton(
        icon: Icons.arrow_downward,
        caption: step,
        tooltip: l10n.remoteDown,
        onPressed: editable ? () => notifier.move(up: -1) : null,
      ),
      _SquareButton.blank,
      _SquareButton(
        icon: Icons.open_with,
        iconSize: remote.coarse ? 26 : 14,
        caption: remote.coarse ? l10n.remoteCoarse : l10n.remoteFine,
        tooltip: remote.coarse ? l10n.remoteCoarseHint : l10n.remoteFineHint,
        onPressed: remote.sewing ? null : notifier.toggleCoarse,
      ),
      _SquareButton(
        icon: Icons.panorama_fish_eye,
        iconSize: switch (remote.hoop) {
          Hoop.large => 26,
          Hoop.medium => 20,
          Hoop.small => 14,
        },
        caption: _hoopName(l10n, remote.hoop),
        tooltip: l10n.remoteNextHoop(_hoopName(l10n, remote.hoop)),
        onPressed: remote.sewing ? null : notifier.nextHoop,
      ),
      _SquareButton(
        icon: Icons.home_outlined,
        caption: l10n.remoteReset,
        tooltip: l10n.remoteResetHint,
        onPressed: editable ? notifier.resetPlacement : null,
      ),
      _SquareButton(
        icon: Icons.rotate_right,
        caption: '45°',
        tooltip: l10n.remoteClockwise(45),
        onPressed: editable ? () => notifier.rotate(45) : null,
      ),
      _SquareButton(
        icon: Icons.rotate_right,
        caption: '1°',
        tooltip: l10n.remoteClockwise(1),
        onPressed: editable ? () => notifier.rotate(1) : null,
      ),
      _SquareButton(
        icon: Icons.rotate_left,
        caption: '1°',
        tooltip: l10n.remoteAnticlockwise(1),
        onPressed: editable ? () => notifier.rotate(-1) : null,
      ),
      _SquareButton(
        icon: Icons.fit_screen,
        caption: '100%',
        tooltip: l10n.remoteFullSize,
        onPressed: editable ? notifier.resetSize : null,
      ),
      _SquareButton(
        icon: Icons.zoom_in,
        caption: '+10%',
        tooltip: l10n.remoteLarger,
        onPressed: editable ? () => notifier.resize(10) : null,
      ),
      _SquareButton(
        icon: Icons.zoom_out,
        caption: '−10%',
        tooltip: l10n.remoteSmaller,
        onPressed: editable ? () => notifier.resize(-10) : null,
      ),
      _SquareButton(
        icon: Icons.looks_one,
        caption: l10n.remoteOneColor,
        tooltip: remote.oneColor
            ? l10n.remoteOneColorOn
            : l10n.remoteOneColorOff,
        selected: remote.oneColor,
        onPressed: editable ? notifier.toggleOneColor : null,
      ),
      _SquareButton(
        icon: Icons.density_medium,
        caption: l10n.remoteDensity,
        tooltip: densityFixed ? l10n.remoteDensityOn : l10n.remoteDensityOff,
        selected: densityFixed,
        onPressed: editable ? notifier.toggleDensityFix : null,
      ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              OutlinedButton.icon(
                icon: const Icon(Icons.add),
                label: Text(l10n.remoteAddFile),
                onPressed: remote.sewing
                    ? null
                    : () => unawaited(_addFile(notifier)),
              ),
              OutlinedButton.icon(
                icon: const Icon(Icons.save_alt),
                label: Text(l10n.remoteSaveAs),
                onPressed: editable
                    ? () => unawaited(
                        saveDesignAs(context, ref, remote.together),
                      )
                    : null,
              ),
              if (remote.sewing)
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: Theme.of(context).colorScheme.error,
                    foregroundColor: Theme.of(context).colorScheme.onError,
                  ),
                  icon: const Icon(Icons.stop),
                  label: Text(l10n.remoteStop),
                  onPressed: remote.stopping ? null : notifier.stop,
                )
              else
                FilledButton.icon(
                  icon: const Icon(Icons.play_arrow),
                  label: Text(l10n.remoteEmbroider),
                  onPressed: canStart
                      ? () => unawaited(notifier.embroider())
                      : null,
                ),
              _PauseButton(remote: remote, onPressed: notifier.togglePause),
              if (remote.sewing && remote.paused)
                for (final (label, by) in [
                  (l10n.remoteFwd10, 10),
                  (l10n.remoteFwd, 1),
                  (l10n.remoteBk, -1),
                  (l10n.remoteBk10, -10),
                ])
                  _StitchButton(
                    remote: remote,
                    label: label,
                    by: by,
                    onPressed: () => notifier.moveStitch(by),
                  ),
              OutlinedButton.icon(
                icon: const Icon(Icons.gps_fixed),
                label: Text(l10n.remoteStartFrom),
                onPressed: canStart
                    ? () => unawaited(notifier.startFrom())
                    : null,
              ),
              // Side by side, however narrow the window is.
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _ScaleField(
                    percent: remote.selected?.percent ?? 100,
                    onChanged: editable ? notifier.setPercent : null,
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    icon: Container(
                      width: 20,
                      height: 20,
                      decoration: BoxDecoration(
                        color: remote.fabric,
                        border: Border.all(
                          color: Theme.of(context).colorScheme.outline,
                        ),
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                    label: Text(l10n.remoteFabric),
                    onPressed: remote.sewing
                        ? null
                        : () => unawaited(
                            _pickFabric(context, remote.fabric, notifier),
                          ),
                  ),
                ],
              ),
            ],
          ),
        ),
        if (remote.footUp)
          const _FootUpWarning()
        else if (notice != null)
          Container(
            color: bad
                ? Theme.of(context).colorScheme.errorContainer
                : Theme.of(context).colorScheme.secondaryContainer,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Text(
              notice,
              style: TextStyle(
                color: bad
                    ? Theme.of(context).colorScheme.onErrorContainer
                    : Theme.of(context).colorScheme.onSecondaryContainer,
              ),
            ),
          ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, space) => Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 0, 8),
                  child: SizedBox(
                    width: _SquareButton.rowOfThree,
                    child: Wrap(spacing: 5, runSpacing: 5, children: tools),
                  ),
                ),
                SizedBox(
                  width: math.min(
                    300,
                    (space.maxWidth - _SquareButton.rowOfThree - 16) * 0.4,
                  ),
                  child: _PatternList(remote: remote, notifier: notifier),
                ),
                Expanded(child: _HoopView(remote: remote)),
              ],
            ),
          ),
        ),
        _Details(remote: remote, onStitch: notifier.goToStitch),
      ],
    );
  }
}

class _PauseButton extends StatelessWidget {
  const _PauseButton({required this.remote, required this.onPressed});

  final RemoteEmbroideryState remote;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final able = remote.sewing && !remote.stopping && remote.canPause == true;
    final button = FilledButton.tonalIcon(
      icon: Icon(remote.paused ? Icons.play_arrow : Icons.pause),
      label: Text(remote.paused ? l10n.remoteUnpause : l10n.remotePause),
      onPressed: able ? onPressed : null,
    );
    return remote.sewing && remote.canPause == false
        ? Tooltip(message: l10n.remoteCannotPause, child: button)
        : button;
  }
}

/// Goes forward or back through the stitches of a paused job.
class _StitchButton extends StatelessWidget {
  const _StitchButton({
    required this.remote,
    required this.label,
    required this.by,
    required this.onPressed,
  });

  final RemoteEmbroideryState remote;
  final String label;
  final int by;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final stitch = remote.stitch ?? 1;
    final last = remote.progress?.total ?? 1;
    final able = remote.canMoveStitch && (by < 0 ? stitch > 1 : stitch < last);
    return Tooltip(
      message: remote.canSeek == false
          ? l10n.remoteCannotSeek
          : by < 0
          ? l10n.remoteBack(-by)
          : l10n.remoteForward(by),
      child: OutlinedButton(
        onPressed: able ? onPressed : null,
        child: Text(label),
      ),
    );
  }
}

String _hoopName(AppLocalizations l10n, Hoop hoop) => switch (hoop) {
  Hoop.large => l10n.remoteHoopLarge,
  Hoop.medium => l10n.remoteHoopMedium,
  Hoop.small => l10n.remoteHoopSmall,
};

/// As many digits after the point as it needs, up to two.
String _percent(AppLocalizations l10n, double percent) =>
    NumberFormat('0.##', l10n.localeName).format(percent);

class _HoopView extends StatelessWidget {
  const _HoopView({required this.remote});

  final RemoteEmbroideryState remote;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: Colors.grey.shade100,
      child: Stack(
        fit: StackFit.expand,
        children: [
          RepaintBoundary(
            child: CustomPaint(
              painter: HoopPainter(
                hoop: remote.hoop,
                designs: [for (final p in remote.patterns) p.placed],
                selected: remote.sewing ? null : remote.selected?.placed,
                fits: remote.fits,
                oneColor: remote.oneColor,
                fabric: remote.fabric,
              ),
            ),
          ),
          if (remote.needle case final needle?)
            CustomPaint(
              painter: CrosshairPainter(hoop: remote.hoop, at: needle),
            ),
          if (remote.patterns.isEmpty)
            Center(
              child: Text(
                AppLocalizations.of(context).remoteNoDesign,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Color(0xFF616161),
                  backgroundColor: Colors.white,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// The patterns in the order they are sewn. One can be selected, taken out, or
/// dragged to another place.
class _PatternList extends StatelessWidget {
  const _PatternList({required this.remote, required this.notifier});

  final RemoteEmbroideryState remote;
  final RemoteEmbroideryNotifier notifier;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final patterns = remote.patterns;
    if (patterns.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
          child: Text(
            l10n.remoteOrder,
            style: Theme.of(context).textTheme.labelMedium,
          ),
        ),
        Expanded(
          child: ReorderableListView.builder(
            padding: const EdgeInsets.only(left: 16, bottom: 8),
            buildDefaultDragHandles: false,
            itemCount: patterns.length,
            onReorderItem: notifier.reorder,
            itemBuilder: (context, i) => _PatternTile(
              key: ValueKey(patterns[i].id),
              index: i,
              pattern: patterns[i],
              selected: patterns[i].id == remote.selectedId,
              fits: patterns[i].fits(remote.hoop),
              enabled: !remote.sewing,
              notifier: notifier,
            ),
          ),
        ),
      ],
    );
  }
}

class _PatternTile extends StatelessWidget {
  const _PatternTile({
    required super.key,
    required this.index,
    required this.pattern,
    required this.selected,
    required this.fits,
    required this.enabled,
    required this.notifier,
  });

  final int index;
  final HoopPattern pattern;
  final bool selected;
  final bool fits;
  final bool enabled;
  final RemoteEmbroideryNotifier notifier;

  Future<void> _editColors(BuildContext context) async {
    final threads = await showThreadColorsDialog(context, pattern.design);
    if (threads != null) notifier.recolor(pattern.id, threads);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              selected: selected,
              button: true,
              child: Material(
                color: selected ? colors.primaryContainer : colors.surface,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(6),
                  side: BorderSide(
                    color: !fits
                        ? colors.error
                        : selected
                        ? colors.primary
                        : colors.outlineVariant,
                    width: selected ? 2 : 1,
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: enabled ? () => notifier.select(pattern.id) : null,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 10,
                    ),
                    child: Text(
                      pattern.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: !fits
                            ? colors.error
                            : selected
                            ? colors.onPrimaryContainer
                            : colors.onSurface,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          IconButton(
            icon: ColorDotsIcon(enabled: enabled),
            iconSize: 20,
            visualDensity: VisualDensity.compact,
            tooltip: l10n.remoteEditColors(pattern.name),
            onPressed: enabled ? () => unawaited(_editColors(context)) : null,
          ),
          IconButton(
            icon: const Icon(Icons.close),
            iconSize: 20,
            visualDensity: VisualDensity.compact,
            tooltip: l10n.remoteRemove(pattern.name),
            onPressed: enabled ? () => notifier.remove(pattern.id) : null,
          ),
          ReorderableDragStartListener(
            index: index,
            enabled: enabled,
            child: MouseRegion(
              cursor: enabled
                  ? SystemMouseCursors.grab
                  : SystemMouseCursors.basic,
              child: Tooltip(
                message: l10n.remoteDrag,
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Icon(
                    Icons.drag_handle,
                    color: enabled ? null : Theme.of(context).disabledColor,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Shows the size of the selected pattern and takes another. What is typed
/// counts on Enter or on leaving the field; until then it may be half a number.
class _ScaleField extends StatefulWidget {
  const _ScaleField({required this.percent, required this.onChanged});

  final double percent;

  /// Null when there is nothing to resize.
  final ValueChanged<double>? onChanged;

  @override
  State<_ScaleField> createState() => _ScaleFieldState();
}

class _ScaleFieldState extends State<_ScaleField> {
  final _text = TextEditingController();
  final _focus = FocusNode();

  /// Three digits, and two more after a point or a comma.
  static final _partOfNumber = RegExp(r'^\d{0,3}([.,]\d{0,2})?$');

  void _show() => _text.text = _percent(
    AppLocalizations.of(context),
    widget.percent,
  );

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus) _enter();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // The language decides between a point and a comma.
    _show();
  }

  @override
  void didUpdateWidget(_ScaleField old) {
    super.didUpdateWidget(old);
    if (old.percent != widget.percent) _show();
  }

  @override
  void dispose() {
    _focus.dispose();
    _text.dispose();
    super.dispose();
  }

  void _enter() {
    final percent = double.tryParse(
      _text.text.replaceAll(',', '.').replaceFirst(RegExp(r'\.$'), ''),
    );
    if (percent != null &&
        percent >= RemoteEmbroideryNotifier.minTypedPercent &&
        percent <= RemoteEmbroideryNotifier.maxPercent) {
      widget.onChanged?.call(percent);
      _text.text = _percent(AppLocalizations.of(context), percent);
    } else {
      _show();
    }
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onChanged != null;
    final style = TextStyle(
      color: enabled ? null : Theme.of(context).disabledColor,
    );
    return MergeSemantics(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(AppLocalizations.of(context).remoteScaleLabel, style: style),
          const SizedBox(width: 6),
          SizedBox(
            width: 76,
            child: TextField(
              controller: _text,
              focusNode: _focus,
              enabled: enabled,
              style: style,
              textAlign: TextAlign.right,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              inputFormatters: [
                TextInputFormatter.withFunction(
                  (before, after) =>
                      _partOfNumber.hasMatch(after.text) ? after : before,
                ),
              ],
              decoration: const InputDecoration(
                isDense: true,
                contentPadding: EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 8,
                ),
                border: OutlineInputBorder(),
              ),
              onSubmitted: (_) => _enter(),
              // Before the button that was pressed instead does its work.
              onTapOutside: (_) {
                _enter();
                _focus.unfocus();
              },
            ),
          ),
          const SizedBox(width: 4),
          Text('%', style: style),
        ],
      ),
    );
  }
}

class _SquareButton extends StatelessWidget {
  const _SquareButton({
    required this.icon,
    required this.caption,
    required this.tooltip,
    required this.onPressed,
    this.iconSize = 24,
    this.selected,
  });

  final IconData icon;
  final double iconSize;
  final String caption;
  final String tooltip;
  final VoidCallback? onPressed;

  /// For a button that stays on or off; null for any other.
  final bool? selected;

  static const double _side = 54;

  /// The width of three side by side, 5 apart.
  static const double rowOfThree = 3 * _side + 2 * 5;

  /// Keeps the place of a button where there is none.
  static const Widget blank = SizedBox.square(dimension: _side);

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final on = selected ?? false;
    final button = Tooltip(
      message: tooltip,
      child: SizedBox.square(
        dimension: _side,
        child: OutlinedButton(
          style: OutlinedButton.styleFrom(
            backgroundColor: on ? colors.primary : null,
            foregroundColor: on ? colors.onPrimary : null,
            // Still seen to be on while a job has the buttons switched off.
            disabledBackgroundColor: on ? colors.primaryContainer : null,
            padding: const EdgeInsets.all(2),
            minimumSize: Size.zero,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(6),
            ),
          ),
          onPressed: onPressed,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              SizedBox(
                height: 26,
                child: Center(child: Icon(icon, size: iconSize)),
              ),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  caption,
                  style: const TextStyle(fontSize: 11, height: 1.2),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return selected == null
        ? button
        : MergeSemantics(child: Semantics(toggled: on, child: button));
  }
}

/// Nothing happens until somebody at the machine has read this, so it is not
/// to be taken for one more line of progress.
class _FootUpWarning extends StatelessWidget {
  const _FootUpWarning();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    return Semantics(
      container: true,
      liveRegion: true,
      child: Container(
        color: Colors.amber.shade300,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            const Icon(
              Icons.warning_amber_rounded,
              size: 40,
              color: Colors.black87,
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.remoteFootUp,
                    style: text.titleLarge?.copyWith(
                      color: Colors.black87,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    l10n.remoteFootUpHint,
                    style: text.bodyLarge?.copyWith(color: Colors.black87),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The pattern selected, how it is placed, and how far the job has got.
class _Details extends StatelessWidget {
  const _Details({required this.remote, required this.onStitch});

  final RemoteEmbroideryState remote;

  /// A stitch was typed to go to.
  final ValueChanged<int> onStitch;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final number = NumberFormat('0.0', l10n.localeName);
    String mm(num tenths) => number.format(tenths / 10);
    final pattern = remote.selected;
    final placed = pattern?.placed;
    final progress = remote.progress;
    final stitch = remote.paused ? remote.stitch : null;
    // What the file calls the thread being sewn, or the next one to put on,
    // or the name in Brother's palette of the colour it gives it.
    String? threadName;
    // In a pause it is the one at the stitch looked at.
    final thread = stitch == null
        ? (progress?.thread ?? 0) - 1
        : remote.threadOf(stitch);
    if (progress != null && thread >= 0) {
      final paletteName = switch (remote.threadColors.elementAtOrNull(thread)) {
        final number? => SewingDesign.paletteName(number),
        null => null,
      };
      threadName =
          remote.threadNames.elementAtOrNull(thread) ??
          (paletteName == null ? null : l10n.remoteBrotherPalette(paletteName));
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (progress != null) ...[
            _Progress(
              // Where the number goes depends on the language.
              text: (sewn) => switch (threadName) {
                final name? => l10n.remoteProgressNamed(
                  thread + 1,
                  progress.threads,
                  name,
                  sewn,
                  progress.total,
                ),
                null => l10n.remoteProgress(
                  thread + 1,
                  progress.threads,
                  sewn,
                  progress.total,
                ),
              },
              sewn: stitch ?? progress.sewn,
              onStitch: remote.canMoveStitch ? onStitch : null,
            ),
            const SizedBox(height: 4),
            LinearProgressIndicator(
              value: (stitch ?? progress.sewn) / progress.total,
            ),
            const SizedBox(height: 8),
          ],
          Wrap(
            spacing: 16,
            runSpacing: 2,
            children: [
              if (pattern != null && placed != null) ...[
                Text(
                  pattern.name,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                Text(l10n.stitchCount(placed.stitchCount)),
                Text(
                  l10n.colorCount(remote.oneColor ? 1 : placed.threads.length),
                ),
                Text(
                  l10n.patternSize(
                    mm(placed.bounds.width),
                    mm(placed.bounds.height),
                  ),
                ),
                Text(l10n.remoteRotation(pattern.degrees)),
                Text(l10n.remoteScale(_percent(l10n, pattern.percent))),
                Text(l10n.remotePosition(mm(pattern.x), mm(pattern.y))),
              ],
              Text(
                l10n.remoteHoop(
                  _hoopName(l10n, remote.hoop),
                  mm(remote.hoop.width),
                  mm(remote.hoop.height),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// How far the job has got. In a pause the number of the stitch can be typed
/// over, to go to another.
class _Progress extends StatelessWidget {
  const _Progress({
    required this.text,
    required this.sewn,
    required this.onStitch,
  });

  final String Function(String sewn) text;
  final int sewn;

  /// Null when there is no going anywhere.
  final ValueChanged<int>? onStitch;

  /// Not in any name a thread can have.
  static const _here = '\u0000';

  @override
  Widget build(BuildContext context) {
    final go = onStitch;
    if (go == null) return Text(text('$sewn'));
    final parts = text(_here).split(_here);
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(text: parts.first),
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: _StitchField(stitch: sewn, onChanged: go),
          ),
          TextSpan(text: parts.last),
        ],
      ),
    );
  }
}

/// What is typed counts on Enter or on leaving the field.
class _StitchField extends StatefulWidget {
  const _StitchField({required this.stitch, required this.onChanged});

  final int stitch;
  final ValueChanged<int> onChanged;

  @override
  State<_StitchField> createState() => _StitchFieldState();
}

class _StitchFieldState extends State<_StitchField> {
  late final _text = TextEditingController(text: '${widget.stitch}');
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus) _enter();
    });
  }

  @override
  void didUpdateWidget(_StitchField old) {
    super.didUpdateWidget(old);
    if (old.stitch != widget.stitch) _text.text = '${widget.stitch}';
  }

  @override
  void dispose() {
    _focus.dispose();
    _text.dispose();
    super.dispose();
  }

  void _enter() {
    final stitch = int.tryParse(_text.text);
    // One past either end goes to that end, which may be where it is.
    _text.text = '${widget.stitch}';
    if (stitch != null && stitch != widget.stitch) widget.onChanged(stitch);
  }

  @override
  Widget build(BuildContext context) => Semantics(
    label: AppLocalizations.of(context).remoteStitchNumber,
    child: SizedBox(
      width: 84,
      child: TextField(
        controller: _text,
        focusNode: _focus,
        textAlign: TextAlign.right,
        keyboardType: TextInputType.number,
        inputFormatters: [
          FilteringTextInputFormatter.digitsOnly,
          LengthLimitingTextInputFormatter(7),
        ],
        decoration: const InputDecoration(
          isDense: true,
          contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          border: OutlineInputBorder(),
        ),
        onSubmitted: (_) => _enter(),
        // Before the button that was pressed instead does its work.
        onTapOutside: (_) {
          _enter();
          _focus.unfocus();
        },
      ),
    ),
  );
}
