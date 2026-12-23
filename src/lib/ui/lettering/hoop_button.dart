import 'package:flutter/material.dart';

import '../../domain/lettering/lettering_hoop.dart';
import '../../domain/sewing/hoop.dart';
import '../../l10n/app_localizations.dart';

/// The command button that shows the hoop, and opens a menu of them.
class HoopButton extends StatelessWidget {
  const HoopButton({super.key, required this.hoop, required this.onChanged});

  final LetteringHoop? hoop;
  final ValueChanged<LetteringHoop?> onChanged;

  Future<void> _custom(BuildContext context) async {
    final chosen = await showDialog<LetteringHoop>(
      context: context,
      builder: (_) =>
          _CustomHoopDialog(hoop: hoop ?? const LetteringHoop(100, 100)),
    );
    if (chosen != null) onChanged(chosen);
  }

  @override
  Widget build(BuildContext context) {
    final hoop = this.hoop;
    final l10n = AppLocalizations.of(context);
    final choices = [
      (
        'Bernina artista',
        [
          for (final (name, hoop) in [
            (l10n.remoteHoopSmall, Hoop.small),
            (l10n.remoteHoopMedium, Hoop.medium),
            (l10n.remoteHoopLarge, Hoop.large),
          ])
            (name, LetteringHoop.of(hoop)),
        ],
      ),
      (l10n.textHoopOthers, otherHoops),
    ];
    final listed = choices.any((g) => g.$2.any((c) => c.$2.isSameHoop(hoop)));
    Widget item(
      String text, {
      bool chosen = false,
      VoidCallback? onPressed,
      Key? key,
    }) => MenuItemButton(
      key: key,
      leadingIcon: Icon(chosen ? Icons.check : null),
      onPressed: onPressed,
      child: Text(text),
    );
    return MenuAnchor(
      menuChildren: [
        item(
          l10n.textNoHoop,
          chosen: hoop == null,
          onPressed: () => onChanged(null),
        ),
        for (final (heading, hoops) in choices) ...[
          const Divider(height: 1),
          item(heading),
          for (final (name, choice) in hoops)
            item(
              '$name: ${choice.label}',
              chosen: choice.isSameHoop(hoop),
              onPressed: () => onChanged(choice),
            ),
        ],
        const Divider(height: 1),
        item(
          hoop == null || listed
              ? l10n.textHoopCustom
              : '${l10n.textHoopCustom} ${hoop.label}',
          key: const Key('custom hoop'),
          chosen: hoop != null && !listed,
          onPressed: () => _custom(context),
        ),
        const Divider(height: 1),
        item(
          l10n.textHoopTurn,
          key: const Key('turn hoop'),
          onPressed: hoop == null || hoop == hoop.turned
              ? null
              : () => onChanged(hoop.turned),
        ),
      ],
      builder: (context, menu, _) => Tooltip(
        message: l10n.textHoopHint,
        child: FilledButton.tonalIcon(
          key: const Key('hoop'),
          style: FilledButton.styleFrom(
            alignment: Alignment.centerLeft,
            minimumSize: const Size.fromHeight(44),
          ),
          icon: const Icon(Icons.crop_free),
          label: Text(
            hoop?.label ?? l10n.textNoHoop,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          onPressed: () => menu.isOpen ? menu.close() : menu.open(),
        ),
      ),
    );
  }
}

class _CustomHoopDialog extends StatefulWidget {
  const _CustomHoopDialog({required this.hoop});

  final LetteringHoop hoop;

  @override
  State<_CustomHoopDialog> createState() => _CustomHoopDialogState();
}

class _CustomHoopDialogState extends State<_CustomHoopDialog> {
  late final _width = TextEditingController(text: formatMm(widget.hoop.width));
  late final _height = TextEditingController(
    text: formatMm(widget.hoop.height),
  );

  @override
  void dispose() {
    _width.dispose();
    _height.dispose();
    super.dispose();
  }

  /// The hoop typed, or null while it isn't one.
  LetteringHoop? get _typed {
    double? side(TextEditingController c) =>
        double.tryParse(c.text.trim().replaceAll(',', '.'));
    final width = side(_width), height = side(_height);
    if (width == null || height == null) return null;
    final hoop = LetteringHoop(width, height);
    return hoop.isSensible ? hoop : null;
  }

  void _done() {
    final hoop = _typed;
    if (hoop != null) Navigator.pop(context, hoop);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    Widget field(
      Key key,
      String label,
      TextEditingController controller, {
      bool autofocus = false,
    }) => Expanded(
      child: TextField(
        key: key,
        controller: controller,
        autofocus: autofocus,
        decoration: InputDecoration(
          labelText: label,
          suffixText: 'mm',
          border: const OutlineInputBorder(),
        ),
        onChanged: (_) => setState(() {}),
        onSubmitted: (_) => _done(),
      ),
    );
    return AlertDialog(
      title: Text(l10n.textHoopSize),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.textHoopRange(
                formatMm(LetteringHoop.least),
                formatMm(LetteringHoop.most),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                field(
                  const Key('hoop width'),
                  l10n.textHoopWidth,
                  _width,
                  autofocus: true,
                ),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 8),
                  child: Text('×'),
                ),
                field(const Key('hoop height'), l10n.textHoopHeight, _height),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: _typed == null ? null : _done,
          child: Text(l10n.textHoopUse),
        ),
      ],
    );
  }
}
