import 'dart:async';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../domain/sewing/hoop.dart';
import '../../l10n/app_localizations.dart';
import '../../state/remote_embroidery.dart';
import '../../state/session.dart';
import 'hoop_painter.dart';

/// Opens a design from this computer, places it in a hoop, and has the machine
/// sew it stitch by stitch with the xystitch protocol.
class RemoteEmbroideryTab extends ConsumerWidget {
  const RemoteEmbroideryTab({super.key});

  Future<void> _open(
    String extension,
    void Function(Uint8List data, String name) load,
  ) async {
    final file = await openFile(
      acceptedTypeGroups: [
        XTypeGroup(label: extension.toUpperCase(), extensions: [extension]),
      ],
    );
    if (file == null) return;
    load(await file.readAsBytes(), file.name);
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
    final editable = remote.design != null && !remote.sewing;

    final String? notice;
    var bad = remote.failed;
    if (remote.message != null) {
      notice = remote.message;
    } else if (!remote.fits) {
      notice = l10n.remoteTooBig;
      bad = true;
    } else if (connected && !canSew) {
      notice = l10n.remoteNeedsSerial;
    } else {
      notice = null;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                icon: const Icon(Icons.folder_open),
                label: Text(l10n.remoteOpenExp),
                onPressed: remote.sewing
                    ? null
                    : () => _open('exp', notifier.openExp),
              ),
              OutlinedButton.icon(
                icon: const Icon(Icons.folder_open),
                label: Text(l10n.remoteOpenPes),
                onPressed: remote.sewing
                    ? null
                    : () => _open('pes', notifier.openPes),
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
                  onPressed: editable && remote.fits && canSew && !busy
                      ? () => unawaited(notifier.embroider())
                      : null,
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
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
            ],
          ),
        ),
        const SizedBox(height: 8),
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
          child: ColoredBox(
            color: Colors.grey.shade100,
            child: Stack(
              fit: StackFit.expand,
              children: [
                RepaintBoundary(
                  child: CustomPaint(
                    painter: HoopPainter(
                      hoop: remote.hoop,
                      design: remote.placed,
                      fits: remote.fits,
                    ),
                  ),
                ),
                if (remote.design == null)
                  Center(
                    child: Text(
                      l10n.remoteNoDesign,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Color(0xFF616161),
                        backgroundColor: Colors.white,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        _Details(remote: remote),
      ],
    );
  }
}

String _hoopName(AppLocalizations l10n, Hoop hoop) => switch (hoop) {
  Hoop.large => l10n.remoteHoopLarge,
  Hoop.medium => l10n.remoteHoopMedium,
  Hoop.small => l10n.remoteHoopSmall,
};

class _SquareButton extends StatelessWidget {
  const _SquareButton({
    required this.icon,
    required this.caption,
    required this.tooltip,
    required this.onPressed,
    this.iconSize = 24,
  });

  final IconData icon;
  final double iconSize;
  final String caption;
  final String tooltip;
  final VoidCallback? onPressed;

  static const double _side = 56;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: SizedBox.square(
        dimension: _side,
        child: OutlinedButton(
          style: OutlinedButton.styleFrom(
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

/// What is loaded, how it is placed, and how far the job has got.
class _Details extends StatelessWidget {
  const _Details({required this.remote});

  final RemoteEmbroideryState remote;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final number = NumberFormat('0.0', l10n.localeName);
    String mm(num tenths) => number.format(tenths / 10);
    final placed = remote.placed;
    final progress = remote.progress;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (progress != null) ...[
            Text(
              l10n.remoteProgress(
                progress.thread,
                progress.threads,
                progress.sewn,
                progress.total,
              ),
            ),
            const SizedBox(height: 4),
            LinearProgressIndicator(value: progress.sewn / progress.total),
            const SizedBox(height: 8),
          ],
          Wrap(
            spacing: 16,
            runSpacing: 2,
            children: [
              if (placed != null) ...[
                Text(
                  placed.name,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                Text(l10n.stitchCount(placed.stitchCount)),
                Text(l10n.colorCount(placed.threads.length)),
                Text(
                  l10n.patternSize(
                    mm(placed.bounds.width),
                    mm(placed.bounds.height),
                  ),
                ),
                Text(l10n.remoteRotation(remote.degrees)),
                Text(l10n.remoteScale(remote.percent)),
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
