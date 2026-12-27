import 'package:embroidery_communicator/domain/lettering/document.dart';
import 'package:embroidery_communicator/domain/lettering/lettering_hoop.dart';
import 'package:embroidery_communicator/ui/lettering/document_layout.dart';
import 'package:embroidery_communicator/state/lettering_editor.dart';
import 'package:embroidery_communicator/ui/lettering/rich_editor.dart';
import 'package:embroidery_communicator/domain/lettering/planner.dart';
import 'package:embroidery_communicator/ui/lettering/preview_dialog.dart';
import 'package:embroidery_communicator/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'block_fonts.dart';

void main() {
  test('a hoop says what does not fit, and whether turning it helps', () {
    const hoop = LetteringHoop(100, 130);
    expect(hoop.problemWith(100, 130), isNull);
    expect(hoop.problemWith(100.04, 1), isNull, reason: 'files are to 0.1 mm');
    expect(hoop.problemWith(100.1, 1), (wide: 0.1, tall: 0, turnedFits: true));
    expect(hoop.problemWith(120, 135.5), (
      wide: 20,
      tall: 5.5,
      turnedFits: false,
    ));
    expect(hoop.turned.isSameHoop(hoop), isTrue);
  });

  test('a word is split only if it is in a script with spaces', () {
    String? split(String text) => DocumentLayout(
      Document(
        text: text,
        styles: List.filled(
          text.length,
          const CharStyle(family: 'Arial', size: 10),
        ),
        aligns: List.filled(
          '\n'.allMatches(text).length + 1,
          ParagraphAlign.left,
        ),
      ),
      50,
      BlockFonts().textStyle,
    ).splitWord;
    expect(split('ab cd ef'), isNull);
    expect(split('ab\ncde fghijk l'), 'fghijk');
    expect(split('刺繍をする人たち'), isNull);
    expect(split('コーヒーカップ'), isNull);
    expect(split('abcde fghij'), isNull);
  });

  test('the caret is as high as the line it is on, also at the end of it', () {
    for (final text in ['ab', 'ab ', 'ab\nc']) {
      final layout = DocumentLayout(
        Document(
          text: text,
          styles: List.filled(
            text.length,
            const CharStyle(family: 'Arial', size: 72),
          ),
          aligns: List.filled(
            '\n'.allMatches(text).length + 1,
            ParagraphAlign.left,
          ),
        ),
        500,
        BlockFonts().textStyle,
      );
      for (var i = 0; i <= text.length; i++) {
        final caret = layout.caretRect(i);
        final line = i > 2 && text.contains('\n') ? 72.0 : 0.0;
        expect((caret.top, caret.height), (line, 72), reason: '$text at $i');
      }
    }
  });

  // In tests every letter is a square as wide as the size: 72 points, an inch.
  group('the editor', () {
    late EditorController controller;

    Future<Offset> start(
      WidgetTester tester,
      String text,
      LetteringHoop hoop,
    ) async {
      tester.view.physicalSize = const Size(800, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      controller = EditorController(
        style: const CharStyle(family: 'Arial', size: 72),
      )..insertText(text);
      final focus = FocusNode();
      addTearDown(focus.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RichEditor(
              controller: controller,
              focusNode: focus,
              textStyle: BlockFonts().textStyle,
              hasVertical: BlockFonts().hasVertical,
              hoop: hoop,
            ),
          ),
        ),
      );
      return tester.getCenter(find.byType(RichEditor));
    }

    testWidgets('wraps to the hoop, with the text in the middle of it', (
      tester,
    ) async {
      // 3 inches by 4: 216 by 288 points, which has room to spare.
      final middle = await start(
        tester,
        'abcdef',
        const LetteringHoop(76.2, 101.6),
      );
      expect(controller.lineLength, closeTo(216, 1e-6));
      // Two lines of three: "e" is the middle of the lower one.
      await tester.tapAt(middle + const Offset(-30, 36));
      await tester.pump(const Duration(seconds: 1));
      expect(controller.selection, const TextSelection.collapsed(offset: 4));
    });

    testWidgets('makes a big hoop smaller to show all of it', (tester) async {
      // 1104 points high, twice the 552 there is room for.
      final middle = await start(
        tester,
        'abcdef',
        const LetteringHoop(76.2, 1104 / 72 * 25.4),
      );
      expect(
        controller.lineLength,
        closeTo(216, 1e-6),
        reason: 'the stitches are the size they were',
      );
      await tester.tapAt(middle + const Offset(-15, 18));
      await tester.pump(const Duration(seconds: 1));
      expect(controller.selection, const TextSelection.collapsed(offset: 4));
      expect(find.byType(Scrollable), findsOneWidget);
      expect(
        tester
            .state<ScrollableState>(find.byType(Scrollable))
            .position
            .maxScrollExtent,
        0,
      );
    });

    testWidgets('scrolls to text that runs out of the hoop', (tester) async {
      await start(
        tester,
        'a\nb\nc\nd\ne\nf\ng\nh\ni\nj',
        const LetteringHoop(50, 50),
      );
      final view = tester
          .state<ScrollableState>(find.byType(Scrollable))
          .position;
      expect(view.maxScrollExtent, 720 + 48 - 600);
      // From the start, as the caret is already at the end.
      controller.moveTo(0);
      await tester.pumpAndSettle();
      controller.moveTo(19);
      await tester.pumpAndSettle();
      expect(view.pixels, view.maxScrollExtent);
      controller.moveTo(0);
      await tester.pumpAndSettle();
      expect(
        view.pixels,
        lessThanOrEqualTo(24),
        reason: 'the first line is in view',
      );
    });
  });

  testWidgets('the preview says when the stitches do not fit', (tester) async {
    const stitches = [
      Stitch(0, 0, jump: true),
      Stitch(1012, 0),
      Stitch(1012, 300),
    ];
    for (final (hoop, problem) in [
      (const LetteringHoop(101.2, 30), null),
      (const LetteringHoop(100, 100), '1.2 mm too wide for the hoop'),
    ]) {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: StitchPreview(stitches: stitches, hoop: hoop),
          ),
        ),
      );
      final shown = find.byKey(const Key('hoop problem'));
      problem == null
          ? expect(shown, findsNothing)
          : expect(tester.widget<Text>(shown).data, problem);
    }
  });
}
