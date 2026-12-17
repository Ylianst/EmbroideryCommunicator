import 'dart:async';
import 'dart:typed_data';

import 'package:embroidery_communicator/app.dart';
import 'package:embroidery_communicator/domain/sewing/hoop.dart';
import 'package:embroidery_communicator/domain/sewing/sewing_design.dart';
import 'package:embroidery_communicator/protocol/machine_controller.dart';
import 'package:embroidery_communicator/protocol/protocol_timing.dart';
import 'package:embroidery_communicator/protocol/xystitch/xystitch_link.dart';
import 'package:embroidery_communicator/state/remote_embroidery.dart';
import 'package:embroidery_communicator/state/session.dart';
import 'package:embroidery_communicator/ui/widgets/hoop_painter.dart';
import 'package:embroidery_communicator/ui/widgets/remote_embroidery_tab.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_xystitch_machine.dart';

/// 20 mm wide and 40 mm high, in two threads.
final Uint8List _exp = Uint8List.fromList([
  0, 0, 100, 0, 100, 0, //
  0x80, 0x01, 0, 0,
  0, 100, 0, 100, 0, 100, 0, 100,
]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('placing', () {
    late ProviderContainer container;
    late RemoteEmbroideryNotifier notifier;
    RemoteEmbroideryState state() => container.read(remoteEmbroideryProvider);

    setUp(() {
      container = ProviderContainer();
      addTearDown(container.dispose);
      notifier = container.read(remoteEmbroideryProvider.notifier);
    });

    test('turns and sizes, and starts again with another file', () {
      notifier.openExp(_exp, 'L.exp');
      expect(state().placed!.bounds.size, const Size(200, 400));

      notifier.rotate(45);
      notifier.rotate(45);
      expect(state().degrees, 90);
      expect(state().placed!.bounds.size, const Size(400, 200));
      notifier.rotate(1);
      notifier.rotate(-1);
      notifier.rotate(-1);
      expect(state().degrees, 89);
      for (var i = 0; i < 90; i++) {
        notifier.rotate(-1);
      }
      expect(state().degrees, 359);
      notifier.rotate(1);

      notifier.resize(10);
      notifier.resize(10);
      expect(state().percent, 120);
      expect(state().placed!.bounds.size, const Size(240, 480));
      notifier.resize(-10);
      expect(state().percent, 110);
      notifier.resetSize();
      expect(state().percent, 100);
      for (var i = 0; i < 20; i++) {
        notifier.resize(-10);
      }
      expect(state().percent, RemoteEmbroideryNotifier.minPercent);

      notifier.rotate(45);
      notifier.openExp(_exp, 'again.exp');
      expect((state().degrees, state().percent), (0, 100));
    });

    test('knows whether the design fits the hoop chosen', () {
      notifier.openExp(_exp, 'L.exp');
      expect(state().hoop, Hoop.large);
      notifier.nextHoop();
      expect((state().hoop, state().fits), (Hoop.medium, true));
      notifier.nextHoop();
      expect((state().hoop, state().fits), (Hoop.small, true));
      notifier.resize(10);
      expect(state().fits, isFalse);
      notifier.rotate(90);
      expect(state().fits, isTrue);
    });

    test('a file that cannot be read leaves the design alone', () {
      notifier.openExp(_exp, 'L.exp');
      notifier.openPes(_exp, 'L.pes');
      expect(state().message, 'L.pes is not a PES file');
      expect(state().failed, isTrue);
      expect(state().design!.name, 'L.exp');
      notifier.rotate(1);
      expect(state().message, isNull);
    });
  });

  group('embroidering', () {
    late FakeXystitchMachine machine;
    late ProviderContainer container;
    late RemoteEmbroideryNotifier notifier;
    RemoteEmbroideryState state() => container.read(remoteEmbroideryProvider);
    MachineSessionState session() => container.read(machineSessionProvider);

    setUp(() async {
      machine = FakeXystitchMachine();
      container = ProviderContainer(
        overrides: [
          transportFactoryProvider.overrideWithValue(
            (port, {int baudRate = 19200}) => machine,
          ),
          protocolTimingProvider.overrideWithValue(ProtocolTiming.fast),
          controllerTimingProvider.overrideWithValue(ControllerTiming.fast),
          xystitchTimingProvider.overrideWithValue(XystitchTiming.fast),
        ],
      );
      addTearDown(container.dispose);
      await container.read(machineSessionProvider.notifier).connect('COM-TEST');
      expect(session().baudRate, 115200);
      notifier = container.read(remoteEmbroideryProvider.notifier)
        ..openExp(_exp, 'L.exp');
    });

    test('sews what is shown and gives the connection back', () async {
      notifier
        ..rotate(90)
        ..resize(10);
      final placed = state().placed!;
      final job = notifier.embroider();
      expect(state().sewing, isTrue);
      expect(session().busy, isTrue);
      // Nothing else may touch the port, or the design, meanwhile.
      notifier.rotate(1);
      expect(state().degrees, 90);
      final other = container.read(machineSessionProvider.notifier);
      expect((await other.readMemory(0x200100))!.success, isFalse);
      await other.disconnect();
      expect(session().isConnected, isTrue);
      await job;

      expect(machine.sewn, [
        for (final t in placed.threads)
          [for (final p in t) (p.x.round(), p.y.round())],
      ]);
      expect(machine.baudOfBlocks.toSet(), {19200});
      expect(state().sewing, isFalse);
      expect(state().message, 'Finished: 7 stitches');
      expect(state().failed, isFalse);
      expect((session().busy, session().baudRate), (false, 115200));
      expect((await other.readMemory(0x200100))!.success, isTrue);
    });

    test('passes on what the machine asks for, and stops', () async {
      final pressed = Completer<void>();
      final asked = Completer<void>();
      machine.button = (_) => pressed.future;
      container.listen(remoteEmbroideryProvider, (_, next) {
        if ((next.message ?? '').startsWith('Change the thread') &&
            !asked.isCompleted) {
          asked.complete();
        }
      });
      final job = notifier.embroider();
      await asked.future;
      expect(state().progress!.threads, 2);
      notifier.stop();
      expect(state().stopping, isTrue);
      expect(state().message, contains('press "menu"'));
      pressed.complete();
      await job;
      expect(machine.sewn.single, isEmpty);
      expect(state().message, 'Stopped after 0 of 7 stitches');
      expect(session().baudRate, 115200);
    });

    test('knows that the presser foot is up, until it sews', () async {
      final raised = Completer<void>();
      final lowered = Completer<void>();
      final seen = <bool>[];
      machine.button = (thread) async {
        if (thread != 1) return;
        machine.ask('Lower the foot, then hold the reverse button until it sews');
        await lowered.future;
      };
      container.listen(remoteEmbroideryProvider, (was, next) {
        if (was?.footUp != next.footUp) seen.add(next.footUp);
        if (next.footUp && !raised.isCompleted) raised.complete();
      });
      final job = notifier.embroider();
      expect(state().footUp, isFalse);
      await raised.future;
      lowered.complete();
      await job;
      expect(seen, [true, false]);
      expect(state().message, 'Finished: 7 stitches');
    });

    test('says why a job failed, and the connection survives', () async {
      machine.abortWith = (n) => n == 0 ? 'No hoop is attached' : null;
      await notifier.embroider();
      expect(state().message, 'The machine ended the job: No hoop is attached');
      expect(state().failed, isTrue);
      expect(session().busy, isFalse);

      machine.abortWith = null;
      machine.supported = false;
      await notifier.embroider();
      expect(state().message, contains('5.04'));
      machine.supported = true;
      await notifier.embroider();
      expect(state().failed, isFalse);
    });

    test('does not send a design that does not fit', () async {
      notifier
        ..nextHoop()
        ..nextHoop()
        ..resize(10);
      await notifier.embroider();
      expect(machine.sessions, 0);
    });

    test('checks the hoop that is really on the machine', () async {
      machine
        ..hoopWidth = 600
        ..hoopHeight = 390;
      await notifier.embroider();
      expect(state().failed, isTrue);
      expect(state().message, contains('60.0 × 39.0 mm'));
      expect(machine.sewn, isEmpty);
    });
  });

  group('tab', () {
    late ProviderContainer container;

    Future<void> open(WidgetTester tester) async {
      await tester.pumpWidget(
        const ProviderScope(child: EmbroideryCommunicatorApp()),
      );
      await tester.pump();
      container = ProviderScope.containerOf(
        tester.element(find.byType(EmbroideryCommunicatorApp)),
      );
      await tester.tap(find.widgetWithText(Tab, 'Remote Control Embroidery'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    HoopPainter painter(WidgetTester tester) => tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .map((w) => w.painter)
        .whereType<HoopPainter>()
        .single;

    testWidgets('lays the buttons out in the order asked for', (tester) async {
      await open(tester);
      final labels = ['Open EXP file…', 'Open PES file…', 'Embroider'];
      final top = [for (final l in labels) tester.getRect(find.text(l))];
      expect(top[0].right, lessThan(top[1].left));
      expect(top[1].right, lessThan(top[2].left));

      final buttons = find.descendant(
        of: find.byType(RemoteEmbroideryTab),
        matching: find.byType(Tooltip),
      );
      expect(
        [for (final t in tester.widgetList<Tooltip>(buttons)) t.message],
        [
          'Rotate 45° clockwise',
          'Rotate 1° clockwise',
          'Rotate 1° anticlockwise',
          'Set the size to 100%',
          'Increase the size by 10%',
          'Decrease the size by 10%',
          'Change the hoop (now Large)',
        ],
      );
      final squares = [
        for (var i = 0; i < 7; i++) tester.getRect(buttons.at(i)),
      ];
      for (final (i, r) in squares.indexed) {
        expect(r.width, r.height);
        expect(r.top, greaterThan(top[0].bottom));
        if (i > 0) expect(r.left, greaterThan(squares[i - 1].right));
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('the buttons change what is drawn', (tester) async {
      await open(tester);
      expect(painter(tester).design, isNull);
      await tester.tap(find.byTooltip('Rotate 45° clockwise'));
      container.read(remoteEmbroideryProvider.notifier).openExp(_exp, 'L.exp');
      await tester.pump();
      expect(painter(tester).design!.bounds.size, const Size(200, 400));

      for (final tooltip in [
        'Rotate 45° clockwise',
        'Rotate 45° clockwise',
        'Increase the size by 10%',
        'Change the hoop (now Large)',
      ]) {
        await tester.tap(find.byTooltip(tooltip));
        await tester.pump();
      }
      expect(painter(tester).design!.bounds.size, const Size(440, 220));
      expect(painter(tester).hoop, Hoop.medium);
      expect(find.text('Rotation: 90°'), findsOneWidget);
      expect(find.text('Scale: 110%'), findsOneWidget);
      expect(find.text('Hoop: Medium, 100.0 × 130.0 mm'), findsOneWidget);
      // There is no machine to sew it.
      expect(
        tester
            .widget<FilledButton>(
              find.ancestor(
                of: find.text('Embroider'),
                matching: find.bySubtype<FilledButton>(),
              ),
            )
            .onPressed,
        isNull,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('warns that the presser foot is up', (tester) async {
      await open(tester);
      final notifier = container.read(remoteEmbroideryProvider.notifier);
      void waitingFor(String text, {bool stopping = false}) {
        // ignore: invalid_use_of_protected_member
        notifier.state = RemoteEmbroideryState(
          sewing: true,
          stopping: stopping,
          message: text,
        );
      }

      waitingFor('Change the thread, then hold the reverse button');
      await tester.pump();
      expect(find.byIcon(Icons.warning_amber_rounded), findsNothing);

      const machineSays =
          'Lower the foot, then hold the reverse button until it sews';
      waitingFor(machineSays);
      await tester.pump();
      expect(find.byIcon(Icons.warning_amber_rounded), findsOneWidget);
      expect(find.text('The presser foot is up'), findsOneWidget);
      expect(find.textContaining('let go of it first'), findsOneWidget);
      expect(find.text(machineSays), findsNothing);

      waitingFor('Stopping', stopping: true);
      await tester.pump();
      expect(find.text('The presser foot is up'), findsNothing);
      expect(find.text('Stopping'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('the design is still there after another tab', (tester) async {
      await open(tester);
      container.read(remoteEmbroideryProvider.notifier).openExp(_exp, 'L.exp');
      await tester.tap(find.widgetWithText(Tab, 'General'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(Tab, 'Remote Control Embroidery'));
      await tester.pumpAndSettle();
      expect(find.text('L.exp'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  test('the hoop fills the view and keeps its shape', () {
    final painter = HoopPainter(
      hoop: Hoop.medium,
      design: SewingDesign('', const []),
      fits: true,
    );
    expect(painter.scaleFor(const Size(1184, 3000)), 1);
    expect(painter.scaleFor(const Size(3000, 1484)), 1);
  });
}
