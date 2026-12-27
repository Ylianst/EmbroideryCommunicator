import 'package:flutter/material.dart';

import '../../domain/lettering/jumps.dart';
import '../../l10n/app_localizations.dart';

/// The command button that shows which way the thread goes from one letter to
/// the next, and opens a menu of the ways.
class JumpButton extends StatelessWidget {
  const JumpButton({super.key, required this.jumps, required this.onChanged});

  /// Null for straight on.
  final JumpSide? jumps;
  final ValueChanged<JumpSide?> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return MenuAnchor(
      menuChildren: [
        for (final (side, text) in [
          (null, l10n.textJumpsStraight),
          (JumpSide.above, l10n.textJumpsAbove),
          (JumpSide.below, l10n.textJumpsBelow),
        ])
          MenuItemButton(
            key: Key('jumps ${side?.name ?? 'straight'}'),
            leadingIcon: Icon(side == jumps ? Icons.check : null),
            onPressed: () => onChanged(side),
            child: Text(text),
          ),
      ],
      builder: (context, menu, _) => Tooltip(
        message: l10n.textJumpsHint,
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
