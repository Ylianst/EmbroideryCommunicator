import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:embroidery_communicator/app.dart';
import 'package:embroidery_communicator/domain/sewing/design_format.dart';
import 'package:embroidery_communicator/domain/sewing/hoop.dart';
import 'package:embroidery_communicator/domain/sewing/sewing_design.dart';
import 'package:embroidery_communicator/protocol/machine_controller.dart';
import 'package:embroidery_communicator/protocol/protocol_timing.dart';
import 'package:embroidery_communicator/protocol/xystitch/xystitch_link.dart';
import 'package:embroidery_communicator/state/remote_embroidery.dart';
import 'package:embroidery_communicator/state/session.dart';
import 'package:embroidery_communicator/ui/widgets/hoop_painter.dart';
import 'package:embroidery_communicator/ui/widgets/remote_embroidery_tab.dart';
import 'package:embroidery_communicator/ui/widgets/stitch_painter.dart';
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

/// Satin 4 mm wide and 10 mm long, with 0.4 mm between the stitches.
final Uint8List _satin = Uint8List.fromList([
  for (var i = 0; i < 50; i++) ...[i.isEven ? 40 : 256 - 40, 2],
]);

/// One stitch, in a file that is no EXP.
final Uint8List _pes = Uint8List.fromList([
  ...'#PES0001'.codeUnits, 12, 0, 0, 0, //
  ...List.filled(532, 0),
  5, 5, 5, 5, 0xFF,
]);

/// Keeps the paths drawn on it.
class _Paths extends Fake implements Canvas {
  final paths = <(Path, Paint)>[];

  @override
  void drawPath(Path path, Paint paint) => paths.add((path, paint));

  @override
  void save() {}
  @override
  void restore() {}
  @override
  void translate(double dx, double dy) {}
  @override
  void clipRect(Rect rect, {
    ui.ClipOp clipOp = ui.ClipOp.intersect,
    bool doAntiAlias = true,
  }) {}
  @override
  void drawRRect(RRect rrect, Paint paint) {}
  @override
  void drawRect(Rect rect, Paint paint) {}
  @override
  void drawLine(Offset p1, Offset p2, Paint paint) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('placing', () {
    late ProviderContainer container;
    late RemoteEmbroideryNotifier notifier;
    RemoteEmbroideryState state() => container.read(remoteEmbroideryProvider);
    HoopPattern selected() => state().selected!;
    List<String> names() => [for (final p in state().patterns) p.name];

    setUp(() {
      container = ProviderContainer();
      addTearDown(container.dispose);
      notifier = container.read(remoteEmbroideryProvider.notifier);
    });

    test('turns and sizes, and another file starts afresh', () {
      notifier.addFile(_exp, 'L.exp');
      expect(selected().placed.bounds.size, const Size(200, 400));

      notifier.rotate(45);
      notifier.rotate(45);
      expect(selected().degrees, 90);
      expect(selected().placed.bounds.size, const Size(400, 200));
      notifier.rotate(1);
      notifier.rotate(-1);
      notifier.rotate(-1);
      expect(selected().degrees, 89);
      for (var i = 0; i < 90; i++) {
        notifier.rotate(-1);
      }
      expect(selected().degrees, 359);
      notifier.rotate(1);

      notifier.resize(10);
      notifier.resize(10);
      expect(selected().percent, 120);
      expect(selected().placed.bounds.size, const Size(240, 480));
      notifier.resize(-10);
      expect(selected().percent, 110);
      notifier.resetSize();
      expect(selected().percent, 100);
      for (var i = 0; i < 20; i++) {
        notifier.resize(-10);
      }
      expect(selected().percent, RemoteEmbroideryNotifier.minPercent);

      notifier.rotate(45);
      notifier.addFile(_exp, 'again.exp');
      expect((selected().degrees, selected().percent), (0, 100));
    });

    test('Reset puts the selected one back as it was added', () {
      notifier.addFile(_exp, 'first.exp');
      notifier.rotate(45);
      notifier.addFile(_exp, 'L.exp');
      notifier
        ..rotate(45)
        ..rotate(1)
        ..resize(10)
        ..toggleDensityFix()
        ..move(right: 1, up: -1);
      expect(
        (selected().degrees, selected().percent, selected().x, selected().y),
        (46, 110, 10, -10),
      );
      notifier.resetPlacement();
      expect(
        (selected().degrees, selected().percent, selected().x, selected().y),
        (0, 100, 0, 0),
      );
      // Only the one selected, and its density setting is its own.
      expect(selected().densityFixed, isTrue);
      expect(state().patterns.first.degrees, 45);
    });

    test('knows whether the design fits the hoop chosen', () {
      notifier.addFile(_exp, 'L.exp');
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
      notifier.addFile(_exp, 'L.exp');
      notifier.addFile(_exp, 'L.pes');
      expect(state().message, 'L.pes is not a PES file');
      expect(state().failed, isTrue);
      notifier.addFile(_exp, 'L.dst');
      expect(state().message, 'L.dst is not a DST file');
      notifier.addFile(_exp, 'L.JEF');
      expect(state().message, 'L.JEF is not a JEF file this can read');
      notifier.addFile(_exp, 'L.vp3');
      expect(state().message, 'L.vp3 is not a VP3 file this can read');
      notifier.addFile(_exp, 'L.xxx');
      expect(state().message, 'L.xxx is not an XXX file this can read');
      expect(names(), ['L.exp']);
      notifier.rotate(1);
      expect(state().message, isNull);
    });

    test('knows the format by the name, in capitals or not', () {
      notifier
        ..addFile(_exp, 'a.exp')
        ..addFile(_exp, 'b.EXP')
        ..addFile(_pes, 'c.pes')
        ..addFile(_pes, 'd.two.PES');
      expect(state().message, isNull);
      expect(names(), ['a.exp', 'b.EXP', 'c.pes', 'd.two.PES']);
      final design = DesignFormat.pes.read(_pes, 'x');
      notifier
        ..addFile(DesignFormat.dst.write(design), 'e.dst')
        ..addFile(DesignFormat.jef.write(design), 'f.JEF')
        ..addFile(DesignFormat.vp3.write(design), 'g.VP3')
        ..addFile(DesignFormat.xxx.write(design), 'h.xxx');
      expect(state().message, isNull);
      expect(names().skip(4), ['e.dst', 'f.JEF', 'g.VP3', 'h.xxx']);
      for (final name in ['e.hus', 'pes.', 'exp', 'f']) {
        notifier.addFile(_exp, name);
        expect(
          state().message,
          '$name is not a PES, EXP, DST, JEF, VP3 or XXX file',
        );
        expect(state().failed, isTrue);
      }
      expect(state().patterns, hasLength(8));
    });

    test('the buttons change the selected pattern and no other', () {
      notifier
        ..addFile(_exp, 'a.exp')
        ..addFile(_exp, 'b.exp');
      expect(selected().name, 'b.exp');
      notifier
        ..rotate(45)
        ..select(state().patterns.first.id)
        ..resize(10)
        ..move(up: 1);
      final [a, b] = state().patterns;
      expect((a.degrees, a.percent, a.y), (0, 110, 10));
      expect((b.degrees, b.percent, b.y), (45, 100, 0));
    });

    test('the arrows move a millimetre or a centimetre', () {
      notifier.addFile(_exp, 'L.exp');
      final before = selected().placed.bounds;
      notifier
        ..move(right: 1)
        ..move(up: -1);
      expect(selected().placed.bounds, before.translate(10, -10));
      notifier
        ..toggleCoarse()
        ..move(right: -1)
        ..move(up: 1);
      expect(selected().placed.bounds, before.translate(-90, 90));
      notifier.toggleCoarse();
      expect(state().coarse, isFalse);
      // It turns and grows about its own middle.
      notifier
        ..rotate(90)
        ..resize(10);
      expect(selected().placed.bounds.center, const Offset(-90, 90));
    });

    test('a pattern over the edge is found, and cannot be lost', () {
      notifier
        ..addFile(_exp, 'a.exp')
        ..addFile(_exp, 'b.exp')
        ..toggleCoarse();
      expect(state().fits, isTrue);
      for (var i = 0; i < 50; i++) {
        notifier.move(right: 1);
      }
      expect(selected().x, Hoop.large.width / 2);
      expect(state().fits, isFalse);
      expect(state().outside!.name, 'b.exp');
      // A smaller hoop leaves it where it is, until it is moved.
      notifier.nextHoop();
      expect(selected().x, Hoop.large.width / 2);
      notifier.move(up: 1);
      expect(selected().x, Hoop.medium.width / 2);
    });

    test('the list can be put in another order', () {
      for (final name in ['a.exp', 'b.exp', 'c.exp']) {
        notifier.addFile(_exp, name);
      }
      notifier.reorder(2, 0);
      expect(names(), ['c.exp', 'a.exp', 'b.exp']);
      expect(selected().name, 'c.exp');
      notifier.reorder(0, 1);
      expect(names(), ['a.exp', 'c.exp', 'b.exp']);
    });

    test('something stays selected while there is anything left', () {
      for (final name in ['a.exp', 'b.exp', 'c.exp']) {
        notifier.addFile(_exp, name);
      }
      int id(String name) =>
          state().patterns.firstWhere((p) => p.name == name).id;
      notifier
        ..nextHoop()
        ..select(id('b.exp'))
        ..remove(id('a.exp'));
      expect(selected().name, 'b.exp');
      notifier.remove(id('b.exp'));
      expect(selected().name, 'c.exp');
      notifier.remove(id('c.exp'));
      expect(state().selected, isNull);
      expect(state().patterns, isEmpty);
      expect(state().hoop, Hoop.medium);
      notifier.move(up: 1);
      expect(state().patterns, isEmpty);
    });
  });

  group('one colour', () {
    late ProviderContainer container;
    late RemoteEmbroideryNotifier notifier;
    RemoteEmbroideryState state() => container.read(remoteEmbroideryProvider);

    setUp(() {
      container = ProviderContainer();
      addTearDown(container.dispose);
      notifier = container.read(remoteEmbroideryProvider.notifier);
    });

    test('takes in every pattern, and can be undone', () {
      notifier
        ..addFile(_exp, 'a.exp')
        ..addFile(_exp, 'b.exp');
      final separate = state().together;
      expect(separate.threads, hasLength(4));

      notifier.toggleOneColor();
      expect(state().together.threads.single, hasLength(14));
      expect(state().together.colors, [separate.colors.first]);
      expect(state().threadColors, hasLength(1));
      expect(state().threadNames, hasLength(1));
      // It goes for what comes later too, and the other buttons leave it.
      notifier
        ..addFile(_exp, 'c.exp')
        ..rotate(45)
        ..toggleCoarse()
        ..nextHoop()
        ..reorder(2, 0);
      expect(state().together.threads.single, hasLength(21));

      notifier.toggleOneColor();
      expect(state().together.threads, hasLength(6));
    });

    test('the density fix puts stitches in and takes them out again', () {
      HoopPattern selected() => state().selected!;
      notifier
        ..addFile(_satin, 'a.exp')
        ..addFile(_satin, 'b.exp');
      final stitches = selected().placed.stitchCount;
      notifier.toggleDensityFix();
      expect(selected().densityFixed, isTrue);
      // It is as close as it was.
      expect(selected().placed.stitchCount, stitches);

      for (var i = 0; i < 10; i++) {
        notifier.resize(10);
      }
      final plain = selected().design.placed(percent: 200);
      expect(selected().placed.stitchCount, closeTo(2 * stitches, 2));
      expect(
        selected().placed.bounds.width,
        closeTo(plain.bounds.width, 2),
      );
      expect(
        selected().placed.bounds.height,
        closeTo(plain.bounds.height, 2),
      );
      // Turning and moving it leave the stitches as they are, and it is what
      // is saved and sewn.
      final sized = selected().placed.stitchCount;
      notifier
        ..rotate(45)
        ..rotate(45)
        ..move(right: 1);
      expect(selected().placed.stitchCount, sized);
      expect(selected().placed.bounds.center.dx, closeTo(10, 1));
      expect(
        selected().placed.bounds.height,
        closeTo(plain.bounds.width, 2),
      );
      expect(state().together.stitchCount, stitches + sized);

      // The other pattern has its own.
      notifier.select(state().patterns.first.id);
      expect(selected().densityFixed, isFalse);
      notifier
        ..select(state().patterns.last.id)
        ..toggleDensityFix();
      expect(selected().placed.stitchCount, stitches);
      expect(selected().percent, 200);
    });

    test('is over when there is nothing left in the hoop', () {
      notifier.toggleOneColor();
      expect(state().oneColor, isFalse);
      notifier
        ..addFile(_exp, 'a.exp')
        ..addFile(_exp, 'b.exp')
        ..toggleOneColor()
        ..remove(state().patterns.first.id);
      expect(state().oneColor, isTrue);
      notifier.remove(state().patterns.single.id);
      expect(state().oneColor, isFalse);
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
        ..addFile(_exp, 'L.exp');
    });

    test('sews what is shown and gives the connection back', () async {
      notifier
        ..rotate(90)
        ..resize(10);
      final placed = state().selected!.placed;
      final job = notifier.embroider();
      expect(state().sewing, isTrue);
      expect(session().busy, isTrue);
      // Nothing else may touch the port, or the design, meanwhile.
      final id = state().selectedId!;
      notifier
        ..rotate(1)
        ..move(up: 1)
        ..toggleCoarse()
        ..remove(id)
        ..addFile(_exp, 'late.exp');
      expect(state().coarse, isFalse);
      expect(state().patterns.single.placed, same(placed));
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

    test('sews every pattern, in the order of the list', () async {
      notifier
        ..move(up: 1)
        ..addFile(_pes, 'small.pes')
        ..toggleCoarse()
        ..move(right: -1)
        ..reorder(1, 0);
      final patterns = state().patterns;
      expect([for (final p in patterns) p.name], ['small.pes', 'L.exp']);
      await notifier.embroider();
      expect(machine.sessions, 1);
      expect(machine.stops, [(1, 3), (2, 3), (3, 3)]);
      expect(machine.sewn, [
        for (final p in patterns)
          for (final t in p.placed.threads)
            [for (final p in t) (p.x.round(), p.y.round())],
      ]);
      expect(machine.sewn.first.first.$1, -102);
      expect(state().message, 'Finished: 9 stitches');
      expect(state().patterns, patterns);
    });

    test('sews every pattern in one go in one colour', () async {
      notifier
        ..move(up: 1)
        ..addFile(_pes, 'small.pes')
        ..toggleOneColor();
      final patterns = state().patterns;
      final job = notifier.embroider();
      notifier.toggleOneColor(); // not any more
      expect(state().oneColor, isTrue);
      await job;
      expect(machine.stops, [(1, 1)]);
      expect(machine.sewn, [
        [
          for (final p in patterns)
            for (final t in p.placed.threads)
              for (final p in t) (p.x.round(), p.y.round()),
        ],
      ]);
      expect(state().message, 'Finished: 9 stitches');
      expect(state().oneColor, isTrue);
    });

    test('one colour is not too many, however many there were', () async {
      for (var i = 0; i < 49; i++) {
        notifier.addFile(_exp, '$i.exp');
      }
      notifier.toggleOneColor();
      await notifier.embroider();
      expect(machine.stops, [(1, 1)]);
      expect(state().message, 'Finished: 350 stitches');
    });

    test('counts the threads of all the patterns together', () async {
      for (var i = 0; i < 49; i++) {
        notifier.addFile(_exp, '$i.exp');
      }
      await notifier.embroider();
      expect(machine.sessions, 0);
      expect(state().message, contains('more than 99 thread changes'));
      expect(state().failed, isTrue);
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

    test('pauses and goes on', () async {
      final pressed = Completer<void>();
      machine.button = (thread) => thread == 2 ? pressed.future : Future.value();
      final said = <String?>[];
      container.listen(remoteEmbroideryProvider, (_, next) {
        if (said.lastOrNull != next.message) said.add(next.message);
      });
      notifier.togglePause(); // nothing to pause
      expect(state().paused, isFalse);
      final job = notifier.embroider();
      notifier.togglePause(); // not known yet whether it can
      expect(state().paused, isFalse);
      Future<void> until(bool Function() ready) async {
        while (!ready()) {
          await Future<void>.delayed(const Duration(milliseconds: 1));
        }
      }

      await until(() => machine.stops.length == 2);
      expect(state().canPause, isTrue);
      notifier.togglePause();
      expect(state().paused, isTrue);
      expect(state().message, 'Pausing after this stitch');
      await until(() => state().message!.startsWith('Paused.'));
      expect(machine.paused, isTrue);
      // The needle is still at the last one of the first thread.
      expect(state().stitch, 3);
      expect(state().progress!.sewn, 3);
      expect(state().needle, isNotNull);

      notifier.togglePause();
      expect(state().paused, isFalse);
      expect(state().message, startsWith('Going on.'));
      await until(() => !machine.paused);
      pressed.complete();
      await job;
      expect(state().message, 'Finished: 7 stitches');
      expect(state().paused, isFalse);
      expect(state().canPause, isNull);
    });

    test(
      'looks for a stitch in all the patterns and goes on from it',
      () async {
        Future<void> until(bool Function() ready) async {
          while (!ready()) {
            await Future<void>.delayed(const Duration(milliseconds: 1));
          }
        }

        notifier.addFile(_exp, 'M.exp');
        final [first, second] = state().patterns;
        final design = state().together;
        (int, int) at(int stitch) {
          final p = design.stitchAt(stitch - 1);
          return (p.x.round(), p.y.round());
        }

        expect(state().selectedId, second.id);
        notifier.goToStitch(3); // there is no job
        expect(state().stitch, isNull);

        final job = notifier.startFrom();
        expect(state().sewing, isTrue);
        expect(state().paused, isTrue);
        await until(
          () =>
              state().message ==
              'Paused at stitch 1. Press Unpause '
                  'to sew from this stitch on.',
        );
        expect(state().stitch, 1);
        expect(state().selectedId, first.id);
        expect(machine.seeks, [at(1)]);
        expect(machine.sewn, isEmpty);

        notifier.moveStitch(-1); // there is none
        expect(state().stitch, 1);
        notifier.moveStitch(10);
        expect(state().stitch, 11);
        expect(state().message, 'Moving the hoop…');
        expect(state().selectedId, second.id);
        expect((state().needle!.x.round(), state().needle!.y.round()), at(11));
        await until(() => state().message!.startsWith('Paused at stitch 11'));
        expect(machine.seeks.last, at(11));
        notifier.goToStitch(5000);
        expect(state().stitch, 14);
        notifier.moveStitch(-10);
        expect(state().stitch, 4);
        expect(state().selectedId, first.id);

        // At once, with the hoop still on its way, and after a second thought.
        notifier
          ..togglePause()
          ..togglePause();
        expect(state().message, startsWith('Paused at stitch 4.'));
        notifier.togglePause();
        expect(state().message, startsWith('Going on from stitch 4.'));
        await job;
        expect(state().message, 'Finished: 14 stitches');
        expect(state().stitch, isNull);
        expect(machine.seeks.last, at(4));
        expect(
          [for (final t in machine.sewn) ...t],
          [for (var i = 4; i <= 14; i++) at(i)],
        );
        expect(machine.stops, [(2, 4), (3, 4), (4, 4)]);
        expect(machine.tooSoon, isFalse);
      },
    );

    test('older firmware cannot start from a stitch', () async {
      machine.canSeek = false;
      await notifier.startFrom();
      expect(state().failed, isTrue);
      expect(state().message, contains('5.06'));
      expect(machine.inSession, isFalse);
      expect(session().busy, isFalse);
    });

    test('a machine that cannot pause is not asked to', () async {
      machine.canPause = false;
      final pressed = Completer<void>();
      machine.button = (_) => pressed.future;
      final job = notifier.embroider();
      while (state().canPause == null) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      expect(state().canPause, isFalse);
      notifier.togglePause();
      expect(state().paused, isFalse);
      pressed.complete();
      await job;
      expect(state().message, 'Finished: 7 stitches');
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

    /// The letters of the font in tests are much wider than real ones, so this
    /// is wider than the window is at first.
    Future<void> open(
      WidgetTester tester, {
      // High enough for all the buttons down the left.
      Size size = const Size(1200, 800),
    }) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = size;
      addTearDown(tester.view.reset);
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
      // The size the window opens with. The top ones are on one line there.
      await open(tester, size: const Size(900, 720));
      final labels = ['Add File', 'Save as', 'Embroider'];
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
          'Move up',
          'Move left',
          'Move right',
          'Move down',
          'The arrows move 1 mm. Press for 1 cm.',
          'Change the hoop (now Large)',
          'Put it back in the middle of the hoop, not rotated, at 100%',
          'Rotate 45° clockwise',
          'Rotate 1° clockwise',
          'Rotate 1° anticlockwise',
          'Set the size to 100%',
          'Increase the size by 10%',
          'Decrease the size by 10%',
          'Sew everything in one color, without stopping to change the thread',
          'Density Fix: add or remove stitches so that they are as close '
              'together as at 100%',
        ],
      );
      // Three to a row down the left, the arrows around an empty middle.
      const cells = [1, 3, 5, 7, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19];
      final squares = [
        for (var i = 0; i < cells.length; i++) tester.getRect(buttons.at(i)),
      ];
      final origin = Offset(squares[1].left, squares[0].top);
      // From the left arrow to the right one is two buttons.
      final pitch = (squares[2].left - squares[1].left) / 2;
      expect(pitch, greaterThan(squares[0].width));
      for (final (i, r) in squares.indexed) {
        expect(r.width, r.height);
        expect(r.top, greaterThan(top[0].bottom));
        expect(
          r.topLeft,
          origin + Offset(cells[i] % 3.0, (cells[i] ~/ 3).toDouble()) * pitch,
        );
      }

      // The list beside them, and the hoop beside that from the top down.
      container.read(remoteEmbroideryProvider.notifier).addFile(_exp, 'L.exp');
      await tester.pump();
      final list = tester.getRect(find.text('Stitched from top to bottom'));
      final drawn = find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is HoopPainter,
      );
      final hoop = tester.getRect(drawn);
      final right = squares.map((r) => r.right).reduce(math.max);
      expect(list.left, greaterThan(right));
      expect(hoop.left, greaterThan(list.right));
      expect(hoop.top, lessThan(squares[1].top));
      // Where the window is too low for them all, the buttons scroll.
      expect(hoop.bottom, lessThan(squares.last.bottom));
      await tester.ensureVisible(buttons.last);
      await tester.pumpAndSettle();
      expect(tester.getRect(buttons.last).bottom, lessThan(hoop.bottom));
      expect(tester.getRect(drawn), hoop);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('the buttons change what is drawn', (tester) async {
      await open(tester);
      expect(painter(tester).designs, isEmpty);
      await tester.tap(find.byTooltip('Rotate 45° clockwise'));
      container.read(remoteEmbroideryProvider.notifier).addFile(_exp, 'L.exp');
      await tester.pump();
      expect(painter(tester).designs.single.bounds.size, const Size(200, 400));

      for (final tooltip in [
        'Rotate 45° clockwise',
        'Rotate 45° clockwise',
        'Increase the size by 10%',
        'Change the hoop (now Large)',
      ]) {
        await tester.tap(find.byTooltip(tooltip));
        await tester.pump();
      }
      expect(painter(tester).designs.single.bounds.size, const Size(440, 220));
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

    testWidgets('the scale can be typed', (tester) async {
      await open(tester);
      final field = find.descendant(
        of: find.byType(RemoteEmbroideryTab),
        matching: find.byType(TextField),
      );
      String shown() => tester.widget<TextField>(field).controller!.text;
      final notifier = container.read(remoteEmbroideryProvider.notifier);
      List<double> sizes() => [
        for (final p in container.read(remoteEmbroideryProvider).patterns)
          p.percent,
      ];
      Future<void> type(String text) async {
        await tester.enterText(field, text);
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pump();
      }

      expect(find.text('Scale:'), findsOneWidget);
      // After the buttons, on a line of its own if the window is narrow.
      final button = tester.getRect(find.text('Embroider'));
      final scale = tester.getRect(field);
      expect(scale.left > button.right || scale.top > button.bottom, isTrue);
      expect(tester.widget<TextField>(field).enabled, isFalse);

      notifier.addFile(_exp, 'a.exp');
      await tester.pump();
      expect(tester.widget<TextField>(field).enabled, isTrue);
      expect(shown(), '100');

      await type('73');
      expect(sizes(), [73]);
      expect(painter(tester).designs.single.bounds.size, const Size(146, 292));
      expect(find.text('Scale: 73%'), findsOneWidget);

      // The buttons go on from there and show in the field.
      await tester.tap(find.byTooltip('Increase the size by 10%'));
      await tester.pump();
      expect(shown(), '83');
      for (var i = 0; i < 3; i++) {
        await tester.tap(find.byTooltip('Increase the size by 10%'));
        await tester.pump();
      }
      expect(shown(), '113');

      // Anything that is no size leaves the one it has.
      for (final text in ['0', '0.99', '400.01', '999', '.', '']) {
        await type(text);
        expect(sizes(), [113]);
        expect(shown(), '113');
      }
      for (final (text, size) in [
        ('115', 115.0),
        ('400', 400.0),
        ('66.67', 66.67),
        ('12,5', 12.5),
        ('80.', 80.0),
        ('33.30', 33.3),
      ]) {
        await type(text);
        expect(sizes(), [size]);
      }
      expect(shown(), '33.3');
      expect(find.text('Scale: 33.3%'), findsOneWidget);
      await tester.tap(find.byTooltip('Increase the size by 10%'));
      await tester.pump();
      expect(shown(), '43.3');
      // No more than two digits after the point go in.
      await tester.enterText(field, '66.67');
      await tester.enterText(field, '66.678');
      expect(shown(), '66.67');

      await type('1');
      expect(sizes(), [1]);
      await tester.tap(find.byTooltip('Decrease the size by 10%'));
      await tester.pump();
      expect(sizes(), [1]);

      // Pressing a button counts as having typed it.
      await tester.enterText(field, '50');
      await tester.tap(find.byTooltip('Decrease the size by 10%'));
      await tester.pump();
      expect(sizes(), [40]);
      expect(shown(), '40');

      // It is for the pattern that was selected, and then shows the other's.
      notifier.addFile(_exp, 'b.exp');
      await tester.pump();
      expect(shown(), '100');
      await tester.enterText(field, '65');
      await tester.tap(
        find.descendant(
          of: find.byType(ReorderableListView),
          matching: find.text('a.exp'),
        ),
      );
      await tester.pump();
      expect(sizes(), [40, 65]);
      expect(shown(), '40');
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('the fabric has a colour of its own', (tester) async {
      await open(tester);
      final button = find.widgetWithText(OutlinedButton, 'Fabric');
      final scale = find.descendant(
        of: find.byType(RemoteEmbroideryTab),
        matching: find.byType(TextField),
      );
      expect(
        tester.getRect(button).left,
        greaterThan(tester.getRect(scale).right),
      );
      expect(tester.getRect(button).center.dy, tester.getRect(scale).center.dy);
      expect(painter(tester).fabric, const Color(0xFFFFFFFF));

      // It can be chosen before there is anything on it.
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.text('Choose the fabric color'), findsOneWidget);
      expect(find.textContaining('Brother'), findsNothing);
      await tester.tap(find.byTooltip('#1A2340'));
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(painter(tester).fabric, const Color(0xFFFFFFFF));
      await tester.tap(button);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('#1A2340'));
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      const navy = Color(0xFF1A2340);
      expect(painter(tester).fabric, navy);

      // It stays, whatever happens to the patterns.
      final notifier = container.read(remoteEmbroideryProvider.notifier)
        ..addFile(_exp, 'a.exp')
        ..rotate(45)
        ..nextHoop();
      notifier.remove(container.read(remoteEmbroideryProvider).selectedId!);
      await tester.pump();
      expect(painter(tester).fabric, navy);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('the colours of a pattern can be edited', (tester) async {
      await open(tester);
      final notifier = container.read(remoteEmbroideryProvider.notifier);
      notifier
        ..addFile(_exp, 'a.exp')
        ..addFile(_exp, 'b.exp');
      await tester.pump();
      final blue = StitchPainter.threadColors[0];
      final red = StitchPainter.threadColors[1];
      SewingDesign a() =>
          container.read(remoteEmbroideryProvider).patterns.first.placed;
      Color block(int i) => tester
          .widget<Material>(find.byKey(ValueKey('color block $i')))
          .color!;
      // The number and the name of each thread, after the scale.
      final fields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      String text(int i) =>
          tester.widget<TextField>(fields.at(i)).controller!.text;
      Future<void> edit() async {
        await tester.tap(find.byTooltip('Edit the colors of a.exp'));
        await tester.pumpAndSettle();
      }

      Future<void> press(String label) async {
        await tester.tap(find.text(label).last);
        await tester.pumpAndSettle();
      }

      await edit();
      expect(find.text('Edit the colors of a.exp'), findsOneWidget);
      expect(fields, findsNWidgets(4));
      expect([block(0), block(1)], [blue, red]);
      // An EXP does not say.
      expect([for (var i = 0; i < 4; i++) text(i)], ['', '', '', '']);

      // A number brings its name and colour, and one there is not brings
      // back what was there.
      await tester.enterText(fields.at(0), '20');
      await tester.pump();
      expect(text(1), 'Black');
      expect(block(0), const Color(0xFF000000));
      for (final none in ['2', '65', '0', '']) {
        await tester.enterText(fields.at(0), none);
        await tester.pump();
      }
      expect(block(0), blue);
      expect(text(1), '');
      await tester.enterText(fields.at(0), '5');
      await tester.enterText(fields.at(3), 'Madeira 1147');
      await tester.pump();
      expect(text(1), 'Red');
      expect(block(1), red);
      // Nothing has been done to the pattern yet, nor is it after Cancel.
      expect(a().colors, [null, null]);
      await press('Cancel');
      expect(a().colors, [null, null]);

      await edit();
      expect(text(0), '');
      await tester.enterText(fields.at(0), '5');
      await tester.enterText(fields.at(3), 'Madeira 1147');
      await press('OK');
      expect(a().colors, [5, null]);
      expect(a().threadNames, [null, 'Madeira 1147']);
      final painted = painter(tester).designs;
      expect(HoopPainter.colorOf(painted[0], 0), SewingDesign.paletteColor(5));
      expect(HoopPainter.colorOf(painted[0], 1), red);
      // The other pattern keeps its own.
      expect(HoopPainter.colorOf(painted[1], 0), blue);

      // The block opens a picker. A name that was typed stays.
      await edit();
      await tester.tap(find.byKey(const ValueKey('color block 1')));
      await tester.pumpAndSettle();
      expect(find.text('Choose a color'), findsOneWidget);
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog).last,
          matching: find.byType(TextField),
        ),
        '0a0a0A',
      );
      await press('OK');
      expect(block(1), const Color(0xFF0A0A0A));
      expect([text(2), text(3)], ['20', 'Madeira 1147']);
      await tester.tap(find.byKey(const ValueKey('color block 0')));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('13 Yellow'));
      await press('OK');
      expect([text(0), text(1)], ['13', 'Yellow']);
      // The shades and the hues can be pointed at.
      await tester.tap(find.byKey(const ValueKey('color block 0')));
      await tester.pumpAndSettle();
      await tester.tapAt(
        tester.getTopRight(find.byKey(const ValueKey('shade'))) +
            const Offset(-1, 1),
      );
      await tester.tapAt(
        tester.getCenter(find.byKey(const ValueKey('hue'))),
      );
      await press('OK');
      expect(HSVColor.fromColor(block(0)).hue, closeTo(180, 1));
      await press('OK');
      expect(a().colors.last, 20);

      // It is kept when the pattern is turned and resized, and is saved.
      notifier
        ..select(0)
        ..toggleDensityFix()
        ..resize(50)
        ..rotate(45);
      final shown = a().shownColors;
      expect(shown.last, const Color(0xFF0A0A0A));
      final together = container.read(remoteEmbroideryProvider).together;
      expect(together.colors.sublist(0, 2), a().colors);
      expect(together.threadNames[1], 'Madeira 1147');
      notifier.recolor(0, [
        (number: 5, name: null, shown: null),
        (number: 20, name: null, shown: null),
      ]);
      expect(a().colors, [5, 20]);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('one button puts everything in one colour and back', (
      tester,
    ) async {
      await open(tester);
      final button = find.widgetWithText(OutlinedButton, '1 color');
      expect(tester.widget<OutlinedButton>(button).onPressed, isNull);
      container.read(remoteEmbroideryProvider.notifier)
        ..addFile(_exp, 'a.exp')
        ..addFile(_exp, 'b.exp');
      await tester.pump();
      expect(find.text('Colors: 2'), findsOneWidget);
      expect(painter(tester).oneColor, isFalse);

      await tester.tap(button);
      await tester.pump();
      expect(find.text('Colors: 1'), findsOneWidget);
      expect(painter(tester).oneColor, isTrue);
      expect(tester.getSemantics(button), isSemantics(isToggled: true));

      await tester.tap(
        find.byTooltip(
          'Everything is sewn in one color. Press for the separate colors.',
        ),
      );
      await tester.pump();
      expect(find.text('Colors: 2'), findsOneWidget);
      expect(painter(tester).oneColor, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('one button keeps the stitches as close', (tester) async {
      await open(tester);
      final button = find.widgetWithText(OutlinedButton, 'Density');
      expect(tester.widget<OutlinedButton>(button).onPressed, isNull);
      container.read(remoteEmbroideryProvider.notifier)
        ..addFile(_satin, 'a.exp')
        ..resize(100);
      await tester.pump();
      final stitches = painter(tester).designs.single.stitchCount;

      await tester.tap(button);
      await tester.pump();
      expect(tester.getSemantics(button), isSemantics(isToggled: true));
      expect(
        painter(tester).designs.single.stitchCount,
        closeTo(2 * stitches, 2),
      );
      await tester.tap(
        find.byTooltip(
          'Density Fix is on: the stitches are as close together as at 100%. '
          'Press to scale them with the pattern.',
        ),
      );
      await tester.pump();
      expect(painter(tester).designs.single.stitchCount, stitches);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('the list is left of the hoop and works', (tester) async {
      await open(tester);
      final notifier = container.read(remoteEmbroideryProvider.notifier);
      for (final name in ['a.exp', 'b.exp', 'c.exp']) {
        notifier.addFile(_exp, name);
      }
      await tester.pump();
      final list = find.byType(ReorderableListView);
      Finder tile(String name) =>
          find.descendant(of: list, matching: find.text(name));
      List<String> names() => [
        for (final p in container.read(remoteEmbroideryProvider).patterns)
          p.name,
      ];
      final hoop = tester.getRect(
        find.byWidgetPredicate(
          (w) => w is CustomPaint && w.painter is HoopPainter,
        ),
      );
      expect(tester.getRect(list).right, lessThanOrEqualTo(hoop.left));
      expect(
        tester.getRect(tile('a.exp')).bottom,
        lessThan(tester.getRect(tile('b.exp')).top),
      );
      expect(painter(tester).selected, painter(tester).designs.last);

      await tester.tap(tile('a.exp'));
      await tester.pump();
      expect(painter(tester).selected, painter(tester).designs.first);
      await tester.tap(find.byTooltip('The arrows move 1 mm. Press for 1 cm.'));
      await tester.pump();
      expect(find.text('Coarse'), findsOneWidget);
      await tester.tap(find.byTooltip('Move right'));
      await tester.pump();
      expect(painter(tester).designs.first.bounds.center.dx, 100);
      expect(painter(tester).designs.last.bounds.center.dx, 0);
      expect(find.text('Position: 10.0, 0.0 mm'), findsOneWidget);

      // Take hold of a by its handle and put it at the bottom.
      final handles = find.byIcon(Icons.drag_handle);
      final drag = await tester.startGesture(tester.getCenter(handles.first));
      await tester.pump(const Duration(milliseconds: 100));
      for (var i = 0; i < 10; i++) {
        await drag.moveBy(const Offset(0, 15));
        await tester.pump(const Duration(milliseconds: 50));
      }
      await drag.up();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(names(), ['b.exp', 'c.exp', 'a.exp']);

      await tester.tap(find.byTooltip('Remove c.exp'));
      await tester.pump();
      expect(names(), ['b.exp', 'a.exp']);
      expect(tile('c.exp'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('says which pattern is over the edge', (tester) async {
      await open(tester);
      container.read(remoteEmbroideryProvider.notifier)
        ..addFile(_exp, 'in.exp')
        ..addFile(_exp, 'out.exp')
        ..toggleCoarse();
      for (var i = 0; i < 8; i++) {
        container.read(remoteEmbroideryProvider.notifier).move(right: 1);
      }
      await tester.pump();
      expect(
        find.text('out.exp goes over the edge of this hoop'),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('names the thread when the file does, or its palette', (
      tester,
    ) async {
      await open(tester);
      final notifier = container.read(remoteEmbroideryProvider.notifier);
      final named = HoopPattern(
        id: 1,
        design: SewingDesign(
          'n.pes',
          const [
            [NeedlePoint(0, 0)],
            [NeedlePoint(1, 1)],
          ],
          threadNames: const ['Hanukkah Blue'],
          colors: const [2, 43],
        ),
      );
      void sewing(int thread) {
        // ignore: invalid_use_of_protected_member
        notifier.state = RemoteEmbroideryState(
          patterns: [named, HoopPattern(id: 2, design: named.design)],
          sewing: true,
          progress: (thread: thread, threads: 4, sewn: 1, total: 4),
        );
      }

      sewing(3);
      await tester.pump();
      expect(
        find.text('Thread 3 of 4 [Hanukkah Blue], stitch 1 of 4'),
        findsOneWidget,
      );
      // Its own name before the palette's; the palette's before none.
      sewing(4);
      await tester.pump();
      expect(
        find.text('Thread 4 of 4 [Pink (Brother palette)], stitch 1 of 4'),
        findsOneWidget,
      );
      // ignore: invalid_use_of_protected_member
      notifier.state = RemoteEmbroideryState(
        patterns: [
          HoopPattern(
            id: 3,
            design: SewingDesign('e.exp', const [
              [NeedlePoint(0, 0)],
            ]),
          ),
        ],
        sewing: true,
        progress: (thread: 1, threads: 1, sewn: 0, total: 1),
      );
      await tester.pump();
      expect(find.text('Thread 1 of 1, stitch 0 of 1'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('there is a pause button next to Stop', (tester) async {
      await open(tester);
      final notifier = container.read(remoteEmbroideryProvider.notifier);
      Finder button(String label) => find.ancestor(
        of: find.text(label),
        matching: find.bySubtype<FilledButton>(),
      );
      bool works(String label) =>
          tester.widget<FilledButton>(button(label)).onPressed != null;
      Future<void> show(RemoteEmbroideryState state) async {
        // ignore: invalid_use_of_protected_member
        notifier.state = state;
        await tester.pump();
      }

      expect(works('Pause'), isFalse);
      await show(const RemoteEmbroideryState(sewing: true));
      expect(works('Pause'), isFalse);
      await show(const RemoteEmbroideryState(sewing: true, canPause: false));
      expect(works('Pause'), isFalse);
      expect(
        find.byTooltip('Pausing needs sewing machine firmware 5.05'),
        findsOneWidget,
      );

      await show(const RemoteEmbroideryState(sewing: true, canPause: true));
      expect(
        tester.getRect(button('Pause')).left - tester.getRect(button('Stop')).right,
        inInclusiveRange(1, 12),
      );
      await tester.tap(button('Pause'));
      await tester.pump();
      expect(find.text('Pause'), findsNothing);
      expect(container.read(remoteEmbroideryProvider).paused, isTrue);
      expect(find.text('Pausing after this stitch'), findsOneWidget);
      await tester.tap(button('Unpause'));
      await tester.pump();
      expect(container.read(remoteEmbroideryProvider).paused, isFalse);
      expect(works('Pause'), isTrue);

      await show(
        const RemoteEmbroideryState(sewing: true, canPause: true, stopping: true),
      );
      expect(works('Pause'), isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('a paused job can be moved through', (tester) async {
      await open(tester);
      final notifier = container.read(remoteEmbroideryProvider.notifier)
        ..addFile(_exp, 'L.exp')
        ..addFile(_exp, 'M.exp');
      RemoteEmbroideryState state() => container.read(remoteEmbroideryProvider);
      final patterns = state().patterns;
      Future<void> show({
        int? stitch,
        bool paused = true,
        bool can = true,
      }) async {
        // ignore: invalid_use_of_protected_member
        notifier.state = RemoteEmbroideryState(
          patterns: patterns,
          selectedId: patterns.first.id,
          sewing: true,
          paused: paused,
          canPause: true,
          canSeek: can,
          stitch: stitch,
          progress: (thread: 1, threads: 4, sewn: 2, total: 14),
        );
        await tester.pump();
      }

      const labels = ['Fwd10', 'Fwd', 'Bk', 'Bk10'];
      Finder button(String label) => find.ancestor(
        of: find.text(label),
        matching: find.bySubtype<ButtonStyleButton>(),
      );
      bool works(String label) =>
          tester.widget<ButtonStyleButton>(button(label)).onPressed != null;
      CrosshairPainter? cross() => tester
          .widgetList<CustomPaint>(find.byType(CustomPaint))
          .map((w) => w.painter)
          .whereType<CrosshairPainter>()
          .firstOrNull;
      final number = find.descendant(
        of: find.textContaining('Thread 1 of 4'),
        matching: find.byType(TextField),
      );

      for (final label in labels) {
        expect(find.text(label), findsNothing);
      }
      expect(cross(), isNull);
      await show(paused: false);
      expect(works('Start From'), isFalse);
      expect(find.text('Fwd'), findsNothing);
      expect(find.text('Thread 1 of 4, stitch 2 of 14'), findsOneWidget);

      await show(); // not at rest yet
      expect([for (final l in labels) works(l)], everyElement(isFalse));
      await show(stitch: 2, can: false);
      expect([for (final l in labels) works(l)], everyElement(isFalse));
      expect(
        find.byTooltip(
          'Starting from a chosen stitch needs sewing machine firmware 5.06',
        ),
        findsNWidgets(4),
      );

      await show(stitch: 2);
      expect([for (final l in labels) works(l)], everyElement(isTrue));
      final lefts = [
        for (final l in ['Unpause', ...labels]) tester.getTopLeft(button(l)),
      ];
      for (var i = 1; i < lefts.length; i++) {
        expect(
          lefts[i].dy > lefts[i - 1].dy || lefts[i].dx > lefts[i - 1].dx,
          isTrue,
        );
      }
      expect(cross()!.at, same(patterns.first.placed.stitchAt(1)));

      expect(tester.widget<TextField>(number).controller!.text, '2');
      // Nothing is sewing, so this is only what the screen makes of it.
      await tester.tap(number);
      await tester.enterText(number, '12a');
      expect(tester.widget<TextField>(number).controller!.text, '12');

      await show(stitch: 14);
      expect([for (final l in labels) works(l)], [false, false, true, true]);
      expect(cross()!.at, same(patterns.last.placed.stitchAt(6)));
      await show(stitch: 1);
      expect([for (final l in labels) works(l)], [true, true, false, false]);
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
      container.read(remoteEmbroideryProvider.notifier).addFile(_exp, 'L.exp');
      await tester.tap(find.widgetWithText(Tab, 'General'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(Tab, 'Remote Control Embroidery'));
      await tester.pumpAndSettle();
      // In the list, and over its size and the rest.
      expect(find.text('L.exp'), findsNWidgets(2));
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  test('a thread is drawn in its own colour if it has one', () {
    final design = SewingDesign(
      'd',
      const [
        [NeedlePoint(0, 0)],
        [NeedlePoint(1, 1)],
        [NeedlePoint(2, 2)],
      ],
      colors: const [5, 5, null],
      shownColors: const [null, Color(0xFF123456), null],
    );
    expect(
      [for (var i = 0; i < 3; i++) HoopPainter.colorOf(design, i)],
      [
        SewingDesign.paletteColor(5),
        const Color(0xFF123456),
        StitchPainter.threadColors[2],
      ],
    );
  });

  test('one colour is drawn in one, with the thread between', () {
    final design = SewingDesign('two', const [
      [NeedlePoint(0, 0), NeedlePoint(100, 0)],
      [NeedlePoint(100, 100), NeedlePoint(0, 100)],
    ]);
    // The colours of the stitches, and how many moves each design has.
    (Set<Color>, List<int>) drawn({required bool oneColor}) {
      final canvas = _Paths();
      HoopPainter(
        hoop: Hoop.small,
        designs: [design, design],
        fits: true,
        oneColor: oneColor,
      ).paint(canvas, const Size(500, 500));
      final paths = canvas.paths;
      return (
        {
          for (final (_, paint) in paths)
            if (paint.strokeWidth > 1) paint.color,
        },
        [
          for (final (path, paint) in paths)
            if (paint.strokeWidth < 1) path.computeMetrics().length,
        ],
      );
    }

    final (colors, moves) = drawn(oneColor: false);
    expect(colors, hasLength(2));
    expect(moves, [0, 0]);
    final (color, joined) = drawn(oneColor: true);
    expect(color, {colors.first});
    expect(joined, [1, 2]);
  });

  test('the hoop fills the view and keeps its shape', () {
    final painter = HoopPainter(
      hoop: Hoop.medium,
      designs: const [],
      fits: true,
    );
    expect(painter.scaleFor(const Size(1184, 3000)), 1);
    expect(painter.scaleFor(const Size(3000, 1484)), 1);
  });
}
