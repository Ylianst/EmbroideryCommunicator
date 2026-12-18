import 'package:flutter/material.dart';

import '../../domain/models/embroidery_file.dart';
import '../../l10n/app_localizations.dart';
import 'preview_thumbnail.dart';

enum FileAction { view, download, delete }

/// Menu entries shared by the list-row menu button and the right-click menu.
/// All of them need the machine, so none can be chosen unless it is [enabled].
List<PopupMenuEntry<FileAction>> fileMenuItems(
  EmbroideryFile file,
  AppLocalizations l10n, {
  bool enabled = true,
}) => [
  PopupMenuItem(
    value: FileAction.view,
    enabled: enabled,
    child: Text(l10n.dialogsView),
  ),
  PopupMenuItem(
    value: FileAction.download,
    enabled: enabled,
    child: Text(l10n.dialogsDownloadEllipsis),
  ),
  PopupMenuItem(
    value: FileAction.delete,
    enabled: enabled && !file.isReadOnly,
    child: Text(l10n.dialogsDelete),
  ),
];

/// Shows the file context menu at [globalPosition] and dispatches the choice.
Future<void> showFileContextMenu({
  required BuildContext context,
  required Offset globalPosition,
  required EmbroideryFile file,
  required void Function(FileAction) onAction,
  bool enabled = true,
}) async {
  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
  if (overlay == null) return;
  final action = await showMenu<FileAction>(
    context: context,
    position: RelativeRect.fromRect(
      Rect.fromLTWH(globalPosition.dx, globalPosition.dy, 0, 0),
      Offset.zero & overlay.size,
    ),
    items: fileMenuItems(
      file,
      AppLocalizations.of(context),
      enabled: enabled,
    ),
  );
  if (action != null) onAction(action);
}

/// A single embroidery file row: thumbnail, name, attributes and an action menu.
/// Right-clicking anywhere on the row opens the same actions as a context menu.
class EmbroideryFileTile extends StatelessWidget {
  const EmbroideryFileTile({
    super.key,
    required this.file,
    required this.onAction,
    this.enabled = true,
  });

  final EmbroideryFile file;
  final void Function(FileAction) onAction;

  /// When false, nothing in the menu can be chosen (the machine is busy).
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final tags = <String>[
      if (file.isReadOnly) l10n.dialogsReadOnly,
      if (file.isMemory) l10n.dialogsMemory,
    ];
    return GestureDetector(
      onSecondaryTapDown: (details) => showFileContextMenu(
        context: context,
        globalPosition: details.globalPosition,
        file: file,
        onAction: onAction,
        enabled: enabled,
      ),
      child: ListTile(
        leading: PreviewThumbnail(data: file.previewImageData),
        title: Text(file.fileName, overflow: TextOverflow.ellipsis),
        subtitle: Text(
          tags.isEmpty
              ? l10n.dialogsFileId(file.fileId)
              : '#${file.fileId} · ${tags.join(' · ')}',
        ),
        trailing: PopupMenuButton<FileAction>(
          onSelected: onAction,
          itemBuilder: (context) => fileMenuItems(
            file,
            AppLocalizations.of(context),
            enabled: enabled,
          ),
        ),
      ),
    );
  }
}

/// A large tile showing the pattern preview, name and attribute badges, matching
/// the tile view of the legacy C# application. Tap views the pattern; right-click
/// or long-press opens the context menu.
class EmbroideryFileCard extends StatefulWidget {
  const EmbroideryFileCard({
    super.key,
    required this.file,
    required this.onAction,
    this.tappable = true,
  });

  final EmbroideryFile file;
  final void Function(FileAction) onAction;

  /// When false, tapping the card does nothing and nothing in its menu can be
  /// chosen (e.g. a download is in flight).
  final bool tappable;

  @override
  State<EmbroideryFileCard> createState() => _EmbroideryFileCardState();
}

class _EmbroideryFileCardState extends State<EmbroideryFileCard> {
  Offset _lastPointer = Offset.zero;

  void _openMenu() => showFileContextMenu(
    context: context,
    globalPosition: _lastPointer,
    file: widget.file,
    onAction: widget.onAction,
    enabled: widget.tappable,
  );

  @override
  Widget build(BuildContext context) {
    final file = widget.file;
    return Card(
      clipBehavior: Clip.antiAlias,
      margin: EdgeInsets.zero,
      child: InkWell(
        onTap: widget.tappable
            ? () => widget.onAction(FileAction.view)
            : null,
        onTapDown: (d) => _lastPointer = d.globalPosition,
        onSecondaryTapDown: (d) => _lastPointer = d.globalPosition,
        onSecondaryTap: _openMenu,
        onLongPress: _openMenu,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Center(
                  child: PreviewThumbnail(
                    data: file.previewImageData,
                    size: const Size(96, 82),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                file.fileName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 2),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    '#${file.fileId}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  if (file.isReadOnly) ...[
                    const SizedBox(width: 6),
                    Icon(
                      Icons.lock,
                      size: 14,
                      color: Theme.of(context).hintColor,
                    ),
                  ],
                  if (file.isMemory) ...[
                    const SizedBox(width: 6),
                    Icon(
                      Icons.memory,
                      size: 14,
                      color: Theme.of(context).hintColor,
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

