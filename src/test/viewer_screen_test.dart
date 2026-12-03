import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:embroidery_communicator/domain/exp/exp_parser.dart';
import 'package:embroidery_communicator/l10n/app_localizations.dart';
import 'package:embroidery_communicator/ui/save_exp_file.dart';
import 'package:embroidery_communicator/ui/screens/viewer_screen.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _showViewer(
  WidgetTester tester,
  Uint8List data,
  Future<FileSaveLocation?> Function(String) picker, {
  String filename = 'Rose',
}) => tester.pumpWidget(
  ProviderScope(
    overrides: [expSaveLocationProvider.overrideWithValue(picker)],
    child: MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: ViewerScreen(pattern: ExpFileParser.parseFromBytes(data, filename)),
    ),
  ),
);

Future<void> _saveAndWait(WidgetTester tester) async {
  await tester.runAsync(() async {
    await tester.tap(find.byTooltip('Save pattern'));
    await Future.doWhile(() async {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await tester.pump();
      return tester
              .widget<IconButton>(
                find.widgetWithIcon(IconButton, Icons.save_alt),
              )
              .onPressed ==
          null;
    }).timeout(const Duration(seconds: 5));
  });
  await tester.pumpAndSettle();
}

void main() {
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('pattern-export-test-');
  });

  tearDown(() async {
    await directory.delete(recursive: true);
  });

  for (final trailingStop in [false, true]) {
    testWidgets('saves original EXP bytes with trailing stop=$trailingStop', (
      tester,
    ) async {
      final output = File('${directory.path}\\Rose.exp');
      final bytes = Uint8List.fromList([
        3, 0,
        0x80, 0x7f, // Preserve even commands the viewer does not interpret.
        7, 0,
        if (trailingStop) ...[0x80, 0x81],
      ]);
      await _showViewer(tester, bytes, (name) async {
        expect(name, 'Rose.exp');
        return FileSaveLocation(output.path);
      });
      tester.widget<Slider>(find.byType(Slider)).onChanged!(1);
      await tester.pump();
      await _saveAndWait(tester);

      expect(output.readAsBytesSync(), [3, 0, 0x80, 0x7f, 7, 0]);
      expect(find.text('Saved Rose.exp'), findsOneWidget);
    });
  }

  testWidgets('cancel preserves the file and allows another save', (
    tester,
  ) async {
    final output = File('${directory.path}\\Rose.EXP');
    output.writeAsBytesSync([1, 2, 3]);
    final picker = Completer<FileSaveLocation?>();
    var pickerCalls = 0;
    await _showViewer(tester, Uint8List.fromList([3, 0]), (name) {
      expect(name, 'Rose.EXP');
      pickerCalls++;
      return picker.future;
    }, filename: 'Rose.EXP');
    await tester.tap(find.byTooltip('Save pattern'));
    await tester.pump();
    expect(
      tester
          .widget<IconButton>(find.widgetWithIcon(IconButton, Icons.save_alt))
          .onPressed,
      isNull,
    );
    picker.complete(null);
    await tester.pumpAndSettle();
    expect(output.readAsBytesSync(), [1, 2, 3]);
    expect(find.textContaining('Saved '), findsNothing);
    expect(
      tester
          .widget<IconButton>(find.widgetWithIcon(IconButton, Icons.save_alt))
          .onPressed,
      isNotNull,
    );
    expect(pickerCalls, 1);
  });

  testWidgets(
    'reports a write failure instead of claiming the pattern was saved',
    (tester) async {
      await _showViewer(
        tester,
        Uint8List.fromList([3, 0]),
        (_) async => FileSaveLocation('${directory.path}\\missing\\Rose.exp'),
      );
      await _saveAndWait(tester);
      expect(find.textContaining('Could not save Rose.exp:'), findsOneWidget);
      expect(find.text('Saved Rose.exp'), findsNothing);
    },
  );
}
