import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/exp/exp_writer.dart';
import '../l10n/app_localizations.dart';

final expSaveLocationProvider =
    Provider<Future<FileSaveLocation?> Function(String suggestedName)>(
      (ref) =>
          (suggestedName) => getSaveLocation(suggestedName: suggestedName),
    );

Future<void> saveExpFile(
  BuildContext context,
  WidgetRef ref,
  Uint8List data,
  String filename,
) => saveBytes(context, ref, ExpWriter.stripTrailingStop(data), filename);

/// Asks where to, saves [data] there as it is, and says how that went.
Future<void> saveBytes(
  BuildContext context,
  WidgetRef ref,
  Uint8List data,
  String filename,
) async {
  try {
    final location = await ref.read(expSaveLocationProvider)(filename);
    if (location == null || !context.mounted) return;
    await XFile.fromData(data, name: filename).saveTo(location.path);
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AppLocalizations.of(context).savedFile(filename)),
        ),
      );
    }
  } catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            AppLocalizations.of(context).saveFileError(filename, '$error'),
          ),
        ),
      );
    }
  }
}
