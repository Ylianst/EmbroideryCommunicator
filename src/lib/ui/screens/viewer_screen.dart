import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../domain/models/stitch.dart';
import '../../l10n/app_localizations.dart';
import '../save_exp_file.dart';
import '../widgets/stitch_painter.dart';

/// Displays an embroidery pattern with pan/zoom, a stitch-stepping slider and
/// jump/point toggles.
class ViewerScreen extends ConsumerStatefulWidget {
  const ViewerScreen({super.key, required this.pattern});

  final EmbroideryPattern pattern;

  @override
  ConsumerState<ViewerScreen> createState() => _ViewerScreenState();
}

class _ViewerScreenState extends ConsumerState<ViewerScreen> {
  late int _maxStitches;
  bool _showJumps = true;
  bool _showPoints = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _maxStitches = widget.pattern.stitches.length;
  }

  Future<void> _save(Uint8List data) async {
    setState(() => _saving = true);
    try {
      final name = widget.pattern.fileName;
      final filename = name.isEmpty
          ? 'pattern.exp'
          : name.toLowerCase().endsWith('.exp')
          ? name
          : '$name.exp';
      await saveExpFile(context, ref, data, filename);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pattern = widget.pattern;
    final total = pattern.stitches.length;
    final data = pattern.sourceData;
    final l10n = AppLocalizations.of(context);

    return Scaffold(
      appBar: AppBar(
        title: Text(pattern.fileName.isEmpty ? l10n.pattern : pattern.fileName),
        actions: [
          IconButton(
            tooltip: l10n.savePattern,
            icon: const Icon(Icons.save_alt),
            onPressed: data == null || _saving ? null : () => _save(data),
          ),
          IconButton(
            tooltip: _showJumps ? l10n.hideJumps : l10n.showJumps,
            icon: Icon(_showJumps ? Icons.timeline : Icons.show_chart),
            onPressed: () => setState(() => _showJumps = !_showJumps),
          ),
          IconButton(
            tooltip: _showPoints ? l10n.hidePoints : l10n.showPoints,
            icon: Icon(
              _showPoints ? Icons.blur_on : Icons.blur_circular_outlined,
            ),
            onPressed: () => setState(() => _showPoints = !_showPoints),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: Container(
              color: Colors.grey.shade100,
              child: InteractiveViewer(
                minScale: 0.5,
                maxScale: 20,
                child: CustomPaint(
                  size: Size.infinite,
                  painter: StitchPainter(
                    pattern: pattern,
                    maxStitches: _maxStitches,
                    showJumps: _showJumps,
                    showStitchPoints: _showPoints,
                  ),
                ),
              ),
            ),
          ),
          _StatsBar(pattern: pattern, shown: _maxStitches),
          if (total > 1)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  const Icon(Icons.straighten, size: 18),
                  Expanded(
                    child: Slider(
                      min: 1,
                      max: total.toDouble(),
                      value: _maxStitches.toDouble().clamp(1, total.toDouble()),
                      label: '$_maxStitches',
                      onChanged: (v) =>
                          setState(() => _maxStitches = v.round()),
                    ),
                  ),
                  Text('$_maxStitches / $total'),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _StatsBar extends StatelessWidget {
  const _StatsBar({required this.pattern, required this.shown});

  final EmbroideryPattern pattern;
  final int shown;

  @override
  Widget build(BuildContext context) {
    final bounds = pattern.getBounds();
    final l10n = AppLocalizations.of(context);
    final number = NumberFormat('0.0', l10n.localeName);
    final widthMm = number.format(bounds.width / 10);
    final heightMm = number.format(bounds.height / 10);
    return Padding(
      padding: const EdgeInsets.all(8),
      child: Wrap(
        spacing: 16,
        children: [
          Text(l10n.stitchCount(pattern.totalStitches)),
          Text(l10n.jumpCount(pattern.jumpCount)),
          Text(l10n.colorCount(pattern.colorChangeCount + 1)),
          Text(l10n.patternSize(widthMm, heightMm)),
        ],
      ),
    );
  }
}
