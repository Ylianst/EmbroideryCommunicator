import 'package:flutter/material.dart';

import '../../domain/lettering/document.dart';
import '../../domain/lettering/jumps.dart';
import '../../l10n/app_localizations.dart';

/// The command button that shows which way the thread goes from one letter to
/// the next, and opens a menu of the ways.
class JumpButton extends StatelessWidget {
  const JumpButton({
    super.key,
    required this.jumps,
    required this.flow,
    required this.onChanged,
  });

  /// Null for straight on.
  final JumpSide? jumps;

  /// Lines across have a side above and one below, and columns the left and the
  /// right.
  final TextFlow flow;
  final ValueChanged<JumpSide?> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final jumps = this.jumps?.by(flow);
    return MenuAnchor(
      menuChildren: [
        for (final (side, text) in [
          (null, l10n.textJumpsStraight),
          (JumpSide.above, l10n.textJumpsAbove),
          (JumpSide.below, l10n.textJumpsBelow),
          (JumpSide.left, l10n.textJumpsLeft),
          (JumpSide.right, l10n.textJumpsRight),
        ])
          MenuItemButton(
            key: Key('jumps ${side?.name ?? 'straight'}'),
            leadingIcon: Icon(side == jumps ? Icons.check : null),
            // The others would be across the letters.
            onPressed: side == null || side.by(flow) == side
                ? () => onChanged(side)
                : null,
            child: Text(text),
          ),
      ],
      builder: (context, menu, _) => Tooltip(
        message: flow.isDown ? l10n.textJumpsHintDown : l10n.textJumpsHint,
        child: FilledButton.tonalIcon(
          key: const Key('jumps'),
          style: FilledButton.styleFrom(
            alignment: Alignment.centerLeft,
            minimumSize: const Size.fromHeight(44),
          ),
          icon: const Icon(Icons.timeline),
          label: Text(
            switch (jumps) {
              null => l10n.textJumps,
              JumpSide.above => l10n.textJumpsAreAbove,
              JumpSide.below => l10n.textJumpsAreBelow,
              JumpSide.left => l10n.textJumpsAreLeft,
              JumpSide.right => l10n.textJumpsAreRight,
            },
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          onPressed: () => menu.isOpen ? menu.close() : menu.open(),
        ),
      ),
    );
  }
}
