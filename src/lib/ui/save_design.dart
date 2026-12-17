import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/sewing/design_format.dart';
import '../domain/sewing/sewing_design.dart';
import '../l10n/app_localizations.dart';

/// Where to save a design and as what. The path is empty in a browser, which
/// puts the file called [name] with the downloads.
typedef DesignSaveTarget = ({String path, String name, DesignFormat format});

/// Asks where to save a design called [name] (without an extension) and in
/// which format. Null if it is not to be saved after all.
final designSaveTargetProvider =
    Provider<
      Future<DesignSaveTarget?> Function(BuildContext context, String name)
    >((ref) => _askTarget);

const _panel = MethodChannel('embroidery_communicator/save_panel');

Future<DesignSaveTarget?> _askTarget(BuildContext context, String name) =>
    switch (defaultTargetPlatform) {
      _ when kIsWeb => _askInApp(context, name),
      TargetPlatform.macOS => _askMacOS(context, name),
      TargetPlatform.windows => _askWindows(context, name),
      _ => _askLinux(context, name),
    };

String _nameIn(String path) => path.split(RegExp(r'[/\\]')).last;

/// The panel puts the extension on, changes it with the format, and asks before
/// it replaces a file.
Future<DesignSaveTarget?> _askMacOS(BuildContext context, String name) async {
  const formats = DesignFormat.values;
  final chosen = await _panel.invokeMapMethod<String, Object?>('save', {
    'name': name,
    'formatTitle': AppLocalizations.of(context).remoteFormat,
    'extensions': [for (final f in formats) f.name],
    'labels': [for (final f in formats) f.label],
  });
  if (chosen == null) return null;
  final path = chosen['path']! as String;
  return (
    path: path,
    name: _nameIn(path),
    format: formats[chosen['format']! as int],
  );
}

/// The name is left without an extension: choosing another format in this
/// dialog would not change it.
Future<DesignSaveTarget?> _askWindows(BuildContext context, String name) async {
  final groups = {
    for (final f in DesignFormat.values)
      XTypeGroup(label: '${f.label} (*.${f.name})', extensions: [f.name]): f,
  };
  final location = await getSaveLocation(
    acceptedTypeGroups: groups.keys.toList(),
    suggestedName: name,
  );
  if (location == null || !context.mounted) return null;
  final format = groups[location.activeFilter] ?? DesignFormat.values.first;
  final path = format.nameFor(location.path);
  // It has asked about the path it knows of, not about this one.
  if (path != location.path && !await confirmReplacing(context, path)) {
    return null;
  }
  return (path: path, name: _nameIn(path), format: format);
}

/// file_selector does not say which filter was chosen here, and the dialog
/// does not ask before it replaces a file.
Future<DesignSaveTarget?> _askLinux(BuildContext context, String name) async {
  final chosen = await _askInApp(context, name);
  if (chosen == null) return null;
  final format = chosen.format;
  final location = await getSaveLocation(
    acceptedTypeGroups: [
      XTypeGroup(
        label: format.label,
        extensions: [format.name, format.name.toUpperCase()],
      ),
    ],
    suggestedName: chosen.name,
  );
  if (location == null || !context.mounted) return null;
  final path = format.nameFor(location.path);
  if (!await confirmReplacing(context, path)) return null;
  return (path: path, name: _nameIn(path), format: format);
}

/// True if there is no file at [path], or if it may be replaced.
@visibleForTesting
Future<bool> confirmReplacing(BuildContext context, String path) async {
  try {
    await XFile(path).length();
  } catch (_) {
    return true;
  }
  if (!context.mounted) return false;
  final l10n = AppLocalizations.of(context);
  final replace = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      content: Text(l10n.remoteReplaceFile(_nameIn(path))),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(l10n.remoteReplace),
        ),
      ],
    ),
  );
  return replace ?? false;
}

Future<DesignSaveTarget?> _askInApp(BuildContext context, String name) =>
    showDialog<DesignSaveTarget>(
      context: context,
      builder: (context) => SaveDesignDialog(name: name),
    );

/// The name and the format, where the system's own dialog cannot ask for the
/// format.
class SaveDesignDialog extends StatefulWidget {
  const SaveDesignDialog({super.key, required this.name});

  final String name;

  @override
  State<SaveDesignDialog> createState() => _SaveDesignDialogState();
}

class _SaveDesignDialogState extends State<SaveDesignDialog> {
  late final _name = TextEditingController(text: widget.name);
  var _format = DesignFormat.values.first;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _save() {
    final name = _name.text.trim();
    if (name.isEmpty) return;
    Navigator.pop(context, (
      path: '',
      name: _format.nameFor(name),
      format: _format,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(l10n.remoteSaveAs),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _name,
              autofocus: true,
              decoration: InputDecoration(labelText: l10n.fileName),
              onSubmitted: (_) => _save(),
            ),
            const SizedBox(height: 16),
            DropdownButtonFormField<DesignFormat>(
              initialValue: _format,
              decoration: InputDecoration(labelText: l10n.remoteFormat),
              items: [
                for (final f in DesignFormat.values)
                  DropdownMenuItem(value: f, child: Text(f.label)),
              ],
              onChanged: (f) => setState(() => _format = f ?? _format),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        ValueListenableBuilder(
          valueListenable: _name,
          builder: (context, value, _) => FilledButton(
            onPressed: value.text.trim().isEmpty ? null : _save,
            child: Text(l10n.remoteSave),
          ),
        ),
      ],
    );
  }
}

/// Asks where to, saves [design] there, and says how that went.
Future<void> saveDesignAs(
  BuildContext context,
  WidgetRef ref,
  SewingDesign design,
) async {
  final l10n = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.of(context);
  var name = design.name;
  try {
    final target = await ref.read(designSaveTargetProvider)(
      context,
      // That of several patterns could be longer than a file name may be.
      name.characters.take(100).toString(),
    );
    if (target == null) return;
    name = target.name;
    await XFile.fromData(
      target.format.write(design),
      name: name,
    ).saveTo(target.path);
    messenger.showSnackBar(SnackBar(content: Text(l10n.savedFile(name))));
  } catch (error) {
    messenger.showSnackBar(
      SnackBar(content: Text(l10n.saveFileError(name, '$error'))),
    );
  }
}
