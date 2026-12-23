import 'package:embroidery_communicator/domain/lettering/planner.dart';
import 'package:embroidery_communicator/domain/lettering/sew_time.dart';
import 'package:embroidery_communicator/ui/lettering/preview_dialog.dart';
import 'package:embroidery_communicator/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // A line of 600 stitches, a jump, and 600 more: 2 minutes and a second
  // at 600 a minute.
  final stitches = [
    for (var i = 0; i <= 600; i++) Stitch(i.toDouble(), 0, jump: i == 0),
    for (var i = 0; i <= 600; i++) Stitch(i.toDouble(), 100, jump: i == 0),
  ];

  test('stitches take their share of a minute, and a jump a second', () {
    final time = SewTime(stitches, 600);
    expect(time.total, closeTo(121, 1e-6));
    expect(time.madeBy(0), 1, reason: 'the needle goes down where it starts');
    expect(time.madeBy(1.05), 11);
    expect(time.madeBy(60.5), 601, reason: 'on its way over the jump');
    expect(time.madeBy(1000), stitches.length);
    expect(SewTime(stitches, 1200).total, closeTo(61, 1e-6));
    expect(SewTime(const [], 600).total, 0);
    expect(SewTime(const [], 600).madeBy(1), 0);
  });

  test('times read as on a clock', () {
    expect(clock(0), '0:00');
    expect(clock(75.4), '1:15');
    expect(clock(3605), '1:00:05');
  });

  Future<List<int>> start(WidgetTester tester, Size window) async {
    tester.view.physicalSize = window;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final speeds = <int>[];
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () =>
                  showPreview(context, stitches, onPerMinute: speeds.add),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    return speeds;
  }

  String progress(WidgetTester tester) =>
      tester.widget<Text>(find.byKey(const Key('progress'))).data!;

  testWidgets('the whole design at first; play sews it from the start', (
    tester,
  ) async {
    await start(tester, const Size(1200, 780));
    expect(find.textContaining('about 2:01'), findsOneWidget);
    expect(progress(tester), 'Stitch 1202 of 1202   2:01 / 2:01');

    await tester.tap(find.byKey(const Key('play')));
    await tester.pump(); // the ticker's first tick is its start
    await tester.pump(const Duration(milliseconds: 1015));
    expect(
      progress(tester),
      startsWith('Stitch 305 of 1202   0:30'),
      reason: '30 times as fast',
    );

    await tester.tap(find.byTooltip('Pause'));
    await tester.pump(const Duration(seconds: 1));
    expect(progress(tester), startsWith('Stitch 305 of 1202'));

    // On from there, faster, to the end, where it stops by itself.
    await tester.tap(find.text('100×'));
    await tester.tap(find.byTooltip('Watch it being sewn'));
    await tester.pumpAndSettle();
    expect(progress(tester), 'Stitch 1202 of 1202   2:01 / 2:01');
    expect(find.byTooltip('Watch it being sewn'), findsOneWidget);
  });

  testWidgets('a faster machine takes less time, and is remembered', (
    tester,
  ) async {
    final speeds = await start(tester, const Size(1200, 780));
    await tester.tapAt(tester.getCenter(find.byKey(const Key('position'))));
    await tester.pump();
    final stitch = progress(tester).split(' of ').first;
    await tester.tap(find.byKey(const Key('machine speed')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('1000 stitches/min').last);
    await tester.pumpAndSettle();
    expect(speeds, [1000]);
    expect(find.textContaining('about 1:13'), findsOneWidget);
    expect(
      progress(tester).split(' of ').first,
      stitch,
      reason: 'still at the same stitch',
    );
  });

  testWidgets('it fits the smallest window', (tester) async {
    await start(tester, const Size(520, 600));
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.byKey(const Key('machine speed')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('play')).hitTestable(), findsOneWidget);
    expect(
      find.byKey(const Key('machine speed')).hitTestable(),
      findsOneWidget,
    );
    final drawing = find.byWidgetPredicate(
      (w) => w is CustomPaint && w.painter is StitchPainter,
    );
    expect(tester.getSize(drawing).height, greaterThan(60));
  });
}
