import 'dart:async';

import 'package:embroidery_communicator/domain/sewing/sewing_design.dart';
import 'package:embroidery_communicator/protocol/xystitch/xystitch_block.dart';
import 'package:embroidery_communicator/protocol/xystitch/xystitch_job.dart';
import 'package:embroidery_communicator/protocol/xystitch/xystitch_link.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_xystitch_machine.dart';

String hex(List<int> bytes) => [
  for (final b in bytes) b.toRadixString(16).toUpperCase().padLeft(2, '0'),
].join(' ');

List<(int, int)> positions(List<NeedlePoint> thread) => [
  for (final p in thread) (p.x.round(), p.y.round()),
];

Matcher failsWith(XystitchFailure failure, [String? detail]) => throwsA(
  isA<XystitchException>()
      .having((e) => e.failure, 'failure', failure)
      .having((e) => e.detail, 'detail', detail ?? anything),
);

void main() {
  // The examples printed in the protocol's document.
  test('blocks are the bytes in the specification', () {
    expect(Xystitch.crc('123456789'.codeUnits), 0x29B1);
    expect(
      hex(
        Xystitch.block([
          [Xystitch.start],
        ]),
      ),
      '01 05 10 16 68',
    );
    expect(
      hex(
        Xystitch.block([
          [Xystitch.stop, 1, 2],
        ]),
      ),
      '01 07 52 01 02 C9 AD',
    );
    expect(
      hex(
        Xystitch.block([
          [Xystitch.finish],
        ]),
      ),
      '01 05 60 68 FF',
    );
    expect(hex(Xystitch.block([])), '00 04 5D 8B');
    expect(hex(Xystitch.moveTo(-1, 258)), '34 FF FF 01 02');
  });

  for (final ahead in [true, false]) {
    group(ahead ? 'a job' : 'a job with V5.02', () {
      late FakeXystitchMachine machine;
      late XystitchLink link;
      late List<String> waiting;
      final design = SewingDesign('d', [
        [for (var i = 0; i < 100; i++) NeedlePoint(i - 50.0, 50.0 - i)],
        const [NeedlePoint(-300, 1000), NeedlePoint(7, -8)],
      ]);

      setUp(() async {
        machine = FakeXystitchMachine()..takesAhead = ahead;
        await machine.open();
        waiting = [];
        link = XystitchLink(
          machine,
          timing: XystitchTiming.fast,
          onWaiting: waiting.add,
        );
      });
      tearDown(() => link.dispose());

      void expectSewnOnce() {
        expect(machine.sewn, [for (final t in design.threads) positions(t)]);
        expect(machine.inSession, isFalse);
      }

      test('sews every stitch in order, in full blocks', () async {
        final seen = <SewingProgress>[];
        expect(await sewDesign(link, design, onProgress: seen.add), isTrue);
        expectSewnOnce();
        expect(machine.stops, [(1, 2), (2, 2)]);
        expect(machine.speeds, [50]);
        expect(waiting, hasLength(2));
        // start, stop, 41 + 41 + 18 with the speed in front, stop, 2, finish.
        expect(machine.blockLengths, [5, 7, 252, 250, 112, 7, 16, 5]);
        expect(seen.last, (thread: 2, threads: 2, sewn: 102, total: 102));
        expect(machine.enquiries, 0);
      });

      test('never sews a block twice, whatever gets lost', () async {
        var n = 0;
        bool sometimes(Object _) => ++n % 5 == 0;
        machine.loseBlock = sometimes;
        machine.loseReply = sometimes;
        machine.damageReply = sometimes;
        expect(await sewDesign(link, design), isTrue);
        expectSewnOnce();
        expect(machine.enquiries, greaterThan(0));
      });

      test('sends a refused block again', () async {
        machine.nacks.addAll([2]);
        expect(await sewDesign(link, design), isTrue);
        expectSewnOnce();
      });

      test('waits while the machine tidies up after the last job', () async {
        machine.nacks.addAll(List.filled(20, Xystitch.nackBusy));
        expect(await sewDesign(link, design), isTrue);
        expectSewnOnce();
      });

      test('gives up on a block that is always refused', () async {
        machine.nacks.addAll(List.filled(50, 4));
        await expectLater(
          sewDesign(link, design),
          failsWith(XystitchFailure.refused, '4'),
        );
      });

      test('waits as long as the person at the machine takes', () async {
        machine.button = (_) =>
            Future<void>.delayed(XystitchTiming.fast.askEvery * 8);
        expect(await sewDesign(link, design), isTrue);
        expectSewnOnce();
      });

      test('sends nothing of a design that does not fit the hoop', () async {
        machine
          ..hoopWidth = 600
          ..hoopHeight = 400;
        await expectLater(
          sewDesign(link, design),
          failsWith(XystitchFailure.doesNotFit, '60.0 × 40.0'),
        );
        expect(machine.sewn, isEmpty);
        expect(machine.inSession, isFalse);
      });

      test('reports why the machine ended it, and sends no more', () async {
        machine.abortWith = (sequence) =>
            sequence == 3 ? 'The presser foot was raised while sewing' : null;
        await expectLater(
          sewDesign(link, design),
          failsWith(
            XystitchFailure.aborted,
            'The presser foot was raised while sewing',
          ),
        );
        expect(machine.blockLengths, hasLength(4));
      });

      test('"menu" ends the wait for the button', () async {
        machine.button = (_) async => machine.pressMenu();
        await expectLater(
          sewDesign(link, design),
          failsWith(XystitchFailure.aborted, 'Stopped at the machine'),
        );
      });

      test('stops and closes the session', () async {
        var stop = false;
        machine.sewing = const Duration(milliseconds: 30);
        final complete = await sewDesign(
          link,
          design,
          onProgress: (p) => stop = p.sewn > 0,
          stopRequested: () => stop,
        );
        expect(complete, isFalse);
        expect(machine.sewn.single, hasLength(41));
        expect(machine.inSession, isFalse);
        expect(machine.halts, ahead ? 1 : 0);
      });

      test('tells old firmware from no machine', () async {
        machine.supported = false;
        await expectLater(
          sewDesign(link, design),
          failsWith(XystitchFailure.notSupported),
        );
        machine
          ..supported = true
          ..loseBlock = (_) => true;
        await link.dispose();
        link = XystitchLink(machine, timing: XystitchTiming.fast);
        await expectLater(
          sewDesign(link, design),
          failsWith(XystitchFailure.noAnswer),
        );
      });

      test('a port that goes away is noticed at once', () async {
        machine.button = (_) => machine.close();
        await expectLater(
          sewDesign(link, design),
          failsWith(XystitchFailure.lost),
        );
      });

      test('a lost answer to finish is not a failure', () async {
        machine.loseReply = (_) => !machine.inSession;
        expect(await sewDesign(link, design), isTrue);
        expectSewnOnce();
      });

      test('block numbers go round after 255', () async {
        final long = SewingDesign('long', [
          [for (var i = 0; i < 41 * 300; i++) NeedlePoint(i % 700 - 350, 0)],
        ]);
        expect(await sewDesign(link, long), isTrue);
        expect(machine.sewn.single, positions(long.threads.single));
      });
    });
  }

  group('a machine that takes blocks ahead', () {
    late FakeXystitchMachine machine;
    late XystitchLink link;
    final design = SewingDesign('d', [
      [for (var i = 0; i < 41 * 6; i++) NeedlePoint(i - 50.0, 50)],
      const [NeedlePoint(7, -8)],
    ]);

    setUp(() async {
      machine = FakeXystitchMachine();
      await machine.open();
      link = XystitchLink(machine, timing: XystitchTiming.fast);
    });
    tearDown(() => link.dispose());

    test('gets a whole thread before it has sewn any of it', () async {
      // It sews none of it until what follows has come, so waiting for that
      // would show as an enquiry.
      expect(await sewDesign(link, design), isTrue);
      expect(machine.enquiries, 0);
      expect(machine.sewn.first, positions(design.threads.first));
    });

    test('is waited for when it has no more room', () async {
      machine.store = 4;
      expect(await sewDesign(link, design), isTrue);
      expect(machine.sewn, [for (final t in design.threads) positions(t)]);
    });

    test('reports progress while it sews', () async {
      machine.sewing = const Duration(milliseconds: 5);
      final seen = <int>[];
      await sewDesign(link, design, onProgress: (p) => seen.add(p.sewn));
      expect(seen, containsAllInOrder([for (var i = 0; i <= 6; i++) 41 * i]));
    });

    test('is not mistaken about a lost block by older news', () async {
      var n = 0;
      machine
        ..store = 3
        ..sewing = const Duration(milliseconds: 35)
        ..loseBlock = ((_) => ++n == 6)
        ..loseReply = ((code) => code == Xystitch.received && n == 5);
      expect(await sewDesign(link, design), isTrue);
      expect(machine.sewn, [for (final t in design.threads) positions(t)]);
    });

    test('stops while it waits for the button', () async {
      var stop = false;
      machine.button = (_) {
        stop = true;
        return Completer<void>().future;
      };
      expect(
        await sewDesign(link, design, stopRequested: () => stop),
        isFalse,
      );
      expect(machine.halts, 1);
      expect(machine.inSession, isFalse);
    });

    test('pauses in the middle of a thread and sews on', () async {
      machine.sewing = const Duration(milliseconds: 10);
      var pause = false;
      final sewnAtRest = <int>[];
      final complete = await sewDesign(
        link,
        design,
        onStarted: ({required canPause}) => expect(canPause, isTrue),
        onProgress: (p) {
          if (p.sewn == 82 && sewnAtRest.isEmpty) pause = true;
        },
        pauseRequested: () => pause,
        onPaused: () async {
          // The block that was being sewn is let finish.
          await Future<void>.delayed(const Duration(milliseconds: 30));
          sewnAtRest.add(machine.sewn.single.length);
          await Future<void>.delayed(const Duration(milliseconds: 100));
          sewnAtRest.add(machine.sewn.single.length);
          pause = false;
        },
      );
      expect(complete, isTrue);
      expect(sewnAtRest, hasLength(2));
      expect(sewnAtRest.first, sewnAtRest.last);
      expect(sewnAtRest.last, lessThan(41 * 6));
      expect(machine.sewn, [for (final t in design.threads) positions(t)]);
      expect(machine.pauses, [
        Xystitch.resume, // finding out whether it can
        Xystitch.pause,
        Xystitch.resume,
      ]);
    });

    test('is told again to pause when its answers are lost', () async {
      machine.sewing = const Duration(milliseconds: 10);
      var pause = false;
      var lost = 0;
      final complete = await sewDesign(
        link,
        design,
        onProgress: (p) {
          if (p.sewn != 82 || pause || lost > 0) return;
          pause = true;
          machine.loseReply = (code) => code == Xystitch.status && ++lost <= 5;
        },
        pauseRequested: () => pause,
        onPaused: () => pause = false,
      );
      expect(complete, isTrue);
      expect(lost, greaterThan(5));
      expect(machine.paused, isFalse);
      expect(machine.sewn, [for (final t in design.threads) positions(t)]);
    });

    test('can be stopped while it is paused', () async {
      machine.sewing = const Duration(milliseconds: 10);
      var pause = false;
      var stop = false;
      final complete = await sewDesign(
        link,
        design,
        onProgress: (p) => pause = p.sewn >= 82,
        pauseRequested: () => pause,
        onPaused: () => stop = true,
        stopRequested: () => stop,
      );
      expect(complete, isFalse);
      expect(machine.halts, 1);
    });

    test('is never told to pause if it does not know how', () async {
      machine
        ..canPause = false
        ..sewing = const Duration(milliseconds: 5);
      bool? can;
      final complete = await sewDesign(
        link,
        design,
        onStarted: ({required canPause}) => can = canPause,
        pauseRequested: () => true,
      );
      expect(complete, isTrue);
      expect(can, isFalse);
      expect(machine.pauses, isEmpty);
      expect(machine.sewn, [for (final t in design.threads) positions(t)]);
    });

    test('is heard out when it is slow to say something', () async {
      // A text takes 35 ms at 19200 baud, and is said once. Looking whether
      // to stop must not cut it in two.
      final slow = _SlowMachine();
      await slow.open();
      final asked = <String>[];
      final heard = XystitchLink(
        slow,
        timing: XystitchTiming.fast,
        onWaiting: asked.add,
      );
      addTearDown(heard.dispose);
      expect(
        await sewDesign(heard, design, stopRequested: () => false),
        isTrue,
      );
      expect(asked, hasLength(2));
      expect(asked, everyElement(startsWith('Change the thread')));
    });

    test('stops after all of the design has been sent', () async {
      machine.sewing = const Duration(milliseconds: 20);
      final one = SewingDesign('one', [design.threads.first]);
      var stop = false;
      final complete = await sewDesign(
        link,
        one,
        onProgress: (p) => stop = p.sewn >= 82,
        stopRequested: () => stop,
      );
      expect(complete, isFalse);
      expect(machine.sewn.single.length, lessThan(one.stitchCount));
    });
  });
}

/// Says what it has to say a few bytes at a time.
class _SlowMachine extends FakeXystitchMachine {
  Future<void> _line = Future.value();

  @override
  void emitBytes(List<int> bytes) {
    _line = _line.then((_) async {
      for (var i = 0; i < bytes.length; i += 8) {
        await Future<void>.delayed(const Duration(milliseconds: 3));
        super.emitBytes(bytes.sublist(i, (i + 8).clamp(0, bytes.length)));
      }
    });
  }
}
