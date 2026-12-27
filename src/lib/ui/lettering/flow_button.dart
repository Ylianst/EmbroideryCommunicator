import 'package:flutter/material.dart';

import '../../domain/lettering/document.dart';
import '../../domain/lettering/vertical.dart';
import '../../l10n/app_localizations.dart';
import '../../state/lettering_editor.dart';

/// The command button that shows which way the lines of the text go, and opens
/// a menu of the ways.
class FlowButton extends StatelessWidget {
  const FlowButton({super.key, required this.controller, this.onChanged});

  final EditorController controller;
  final VoidCallback? onChanged;

  void _set(TextFlow flow, bool sideways) {
    controller.setFlow(flow, sideways: sideways);
    onChanged?.call();
  }

  void _down({required bool sideways}) {
    final document = controller.document;
    // Japanese columns go to the left, as do lines turned on their side, but
    // those of upright western letters are read to the right.
    final toRight =
        !sideways &&
        document.text.trim().isNotEmpty &&
        !document.text.runes.any(standsUpright);
    _set(
      document.flow.isDown
          ? document.flow
          : toRight
          ? TextFlow.columnsFromLeft
          : TextFlow.columnsFromRight,
      sideways,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final flow = controller.document.flow;
        final sideways = controller.document.sideways;
        Widget item(
          String name,
          String text,
          bool chosen,
          VoidCallback? onPressed,
        ) => MenuItemButton(
          key: Key('flow $name'),
          leadingIcon: Icon(chosen ? Icons.check : null),
          onPressed: onPressed,
          child: Text(text),
        );
        return MenuAnchor(
          menuChildren: [
            item(
              'across',
              l10n.textFlowAcross,
              !flow.isDown,
              () => _set(TextFlow.across, sideways),
            ),
            item(
              'upright',
              l10n.textFlowUpright,
              flow.isDown && !sideways,
              () => _down(sideways: false),
            ),
            item(
              'sideways',
              l10n.textFlowSideways,
              flow.isDown && sideways,
              () => _down(sideways: true),
            ),
            const Divider(height: 9),
            for (final (way, text) in [
              (TextFlow.columnsFromRight, l10n.textFlowFromRight),
              (TextFlow.columnsFromLeft, l10n.textFlowFromLeft),
            ])
              item(
                way.name,
                text,
                flow == way,
                flow.isDown ? () => _set(way, sideways) : null,
              ),
          ],
          builder: (context, menu, _) => Tooltip(
            message: l10n.textFlowHint,
            child: FilledButton.tonalIcon(
              key: const Key('flow'),
              style: FilledButton.styleFrom(
                alignment: Alignment.centerLeft,
                minimumSize: const Size.fromHeight(44),
              ),
              icon: Icon(
                flow.isDown
                    ? Icons.text_rotate_vertical
                    : Icons.text_rotation_none,
              ),
              label: Text(
                flow.isDown ? l10n.textFlowIsDown : l10n.textFlow,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              onPressed: () => menu.isOpen ? menu.close() : menu.open(),
            ),
          ),
        );
      },
    );
  }
}
