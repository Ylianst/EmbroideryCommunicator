import 'dart:async';
import 'dart:math';

import 'package:embroidery_communicator/domain/sewing/sewing_design.dart';
import 'package:embroidery_communicator/protocol/xystitch/xystitch_block.dart';
import 'package:embroidery_communicator/protocol/xystitch/xystitch_job.dart';
import 'package:embroidery_communicator/protocol/xystitch/xystitch_link.dart';
import 'package:embroidery_communicator/protocol/xystitch/xystitch_packing.dart';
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
          control: JobControl(stopRequested: () => stop),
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
        await sewDesign(
          link,
          design,
          control: JobControl(stopRequested: () => stop),
        ),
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
        onProgress: (p) {
          if (p.sewn == 82 && sewnAtRest.isEmpty) pause = true;
        },
        control: JobControl(
          onStarted: ({required canPause, required canSeek}) {
            expect(canPause, isTrue);
            expect(canSeek, isTrue);
          },
          pauseRequested: () => pause,
          onPaused: (sewn) async {
            // The block that was being sewn is let finish.
            await Future<void>.delayed(const Duration(milliseconds: 30));
            sewnAtRest.add(machine.sewn.single.length);
            await Future<void>.delayed(const Duration(milliseconds: 100));
            sewnAtRest.add(machine.sewn.single.length);
            pause = false;
          },
        ),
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
        control: JobControl(
          pauseRequested: () => pause,
          onPaused: (_) => pause = false,
        ),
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
        control: JobControl(
          pauseRequested: () => pause,
          onPaused: (_) => stop = true,
          stopRequested: () => stop,
        ),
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
        control: JobControl(
          onStarted: ({required canPause, required canSeek}) => can = canPause,
          pauseRequested: () => true,
        ),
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
        await sewDesign(
          heard,
          design,
          control: JobControl(stopRequested: () => false),
        ),
        isTrue,
      );
      expect(asked, hasLength(2));
      expect(asked, everyElement(startsWith('Change the thread')));
    });

    group('going on from another stitch', () {
      final flat = [for (final t in design.threads) ...positions(t)];
      late bool pause;
      late int? chosen;
      late List<int?> rests;
      late List<int> moves;
      late void Function(int? sewn) atRest;
      late void Function(int stitch) there;

      setUp(() {
        pause = false;
        chosen = null;
        rests = [];
        moves = [];
        atRest = (_) {};
        there = (_) {};
        machine.sewing = const Duration(milliseconds: 10);
      });

      Future<bool> sew({
        bool startPaused = false,
        bool Function()? stop,
        void Function(SewingProgress)? onProgress,
      }) => sewDesign(
        link,
        design,
        startPaused: startPaused,
        onProgress: onProgress,
        control: JobControl(
          stopRequested: stop,
          pauseRequested: () => pause,
          stitchRequested: () => chosen,
          onPaused: (sewn) {
            rests.add(sewn);
            atRest(sewn);
          },
          onMoved: (stitch) {
            moves.add(stitch);
            there(stitch);
          },
          onResumed: () => chosen = null,
        ),
      );

      test('sews a part again without another thread', () async {
        atRest = (_) => chosen = 30;
        there = (stitch) {
          if (stitch == 30) {
            chosen = 29;
          } else {
            pause = false;
          }
        };
        final seen = <int>[];
        final complete = await sew(
          onProgress: (p) {
            seen.add(p.sewn);
            if (p.sewn == 82 && rests.isEmpty) pause = true;
          },
        );
        expect(complete, isTrue);
        final before = rests.single!;
        expect(before, inInclusiveRange(82, 41 * 5));
        expect(moves, [30, 29]);
        expect(machine.seeks, [flat[29], flat[28]]);
        expect(machine.sewn, [
          [...flat.take(before), ...flat.sublist(28, 41 * 6)],
          [flat.last],
        ]);
        expect(machine.stops, [(1, 2), (2, 2)]);
        // The progress is that of the design, not of what was sent.
        expect(seen.last, flat.length);
        expect(seen, contains(28 + 41));
        expect(machine.tooSoon, isFalse);
      });

      test('asks for the thread of another color, both ways', () async {
        var first = true;
        machine.button = (thread) async {
          if (thread == 2 && first) {
            first = false;
            pause = true;
            await Completer<void>().future;
          }
        };
        atRest = (_) => chosen = flat.length;
        there = (_) => pause = false;
        expect(await sew(), isTrue);
        // It was on the way to this one already, but nobody can say whether
        // the thread had been changed.
        expect(machine.stops, [(1, 2), (2, 2), (2, 2)]);
        expect(rests, [41 * 6]);
        expect(machine.sewn.last, [flat.last]);

        machine
          ..stops.clear()
          ..sewn.clear()
          ..seeks.clear();
        first = true;
        chosen = null;
        atRest = (_) => chosen = 246;
        expect(await sew(), isTrue);
        // Back to the thread that sewed last, but it may be off by now.
        expect(machine.stops, [(1, 2), (2, 2), (1, 2), (2, 2)]);
        expect(machine.sewn.reversed.take(2), [
          [flat.last],
          [flat[245]],
        ]);
      });

      test('starts from a chosen stitch', () async {
        pause = true;
        chosen = 1;
        there = (stitch) {
          if (stitch == 1) {
            chosen = 200;
          } else {
            pause = false;
          }
        };
        final seen = <(int, int)>[];
        expect(
          await sew(
            startPaused: true,
            onProgress: (p) => seen.add((p.thread, p.sewn)),
          ),
          isTrue,
        );
        expect(rests, [0]);
        expect(moves, [1, 200]);
        expect(seen.take(2), [(1, 0), (1, 199)]);
        expect(machine.stops, [(1, 2), (2, 2)]);
        expect(machine.sewn, [
          flat.sublist(199, 41 * 6),
          [flat.last],
        ]);
        expect(machine.tooSoon, isFalse);
      });

      test('starts from the last color', () async {
        pause = true;
        chosen = flat.length;
        there = (_) => pause = false;
        expect(await sew(startPaused: true), isTrue);
        expect(machine.stops, [(2, 2)]);
        expect(machine.sewn, [
          [flat.last],
        ]);
      });

      test('goes where it was last sent, though it was to go on', () async {
        machine.moving = const Duration(milliseconds: 40);
        pause = true;
        chosen = 10;
        there = (stitch) {
          if (stitch != 10) return;
          chosen = 50;
          pause = false;
        };
        expect(await sew(startPaused: true), isTrue);
        expect(moves, [10, 50]);
        expect(machine.sewn.first, flat.sublist(49, 41 * 6));
      });

      test('gets there when answers are lost', () async {
        var lost = 0;
        pause = true;
        chosen = 100;
        machine.loseReply = (code) =>
            machine.paused && code == Xystitch.status && ++lost % 3 == 1;
        there = (_) => pause = false;
        expect(await sew(startPaused: true), isTrue);
        expect(machine.sewn.first, flat.sublist(99, 41 * 6));
      });

      test('can be stopped before anything is sewn', () async {
        var stop = false;
        pause = true;
        chosen = 5;
        there = (_) => stop = true;
        expect(await sew(startPaused: true, stop: () => stop), isFalse);
        expect(machine.halts, 1);
        expect(machine.sewn, isEmpty);
        expect(machine.inSession, isFalse);
      });

      test('needs V5.06, and lets go of an older machine', () async {
        machine.canSeek = false;
        pause = true;
        chosen = 5;
        await expectLater(
          sew(startPaused: true),
          failsWith(XystitchFailure.cannotSeek),
        );
        expect(machine.inSession, isFalse);
      });

      test('V5.05 still pauses, and says nothing of where', () async {
        machine.canSeek = false;
        atRest = (_) {
          chosen = 3;
          pause = false;
        };
        expect(
          await sew(
            onProgress: (p) {
              if (p.sewn == 82 && rests.isEmpty) pause = true;
            },
          ),
          isTrue,
        );
        expect(rests, [null]);
        expect(moves, isEmpty);
        expect(machine.sewn, [for (final t in design.threads) positions(t)]);
      });
    });

    test('stops after all of the design has been sent', () async {
      machine.sewing = const Duration(milliseconds: 20);
      final one = SewingDesign('one', [design.threads.first]);
      var stop = false;
      final complete = await sewDesign(
        link,
        one,
        onProgress: (p) => stop = p.sewn >= 82,
        control: JobControl(stopRequested: () => stop),
      );
      expect(complete, isFalse);
      expect(machine.sewn.single.length, lessThan(one.stitchCount));
    });
  });

  group('a machine that takes packed stitches', () {
    late FakeXystitchMachine machine;
    late XystitchLink link;
    // Satin, with a jump in the middle, and a thread that goes on from there.
    final design = SewingDesign('d', [
      [
        for (var i = 0; i < 600; i++)
          NeedlePoint(
            i.isEven ? -20 : 21 + i % 3,
            i / 2 + (i < 300 ? -500 : 0),
          ),
      ],
      const [NeedlePoint(-775, 1300), NeedlePoint(775, -1300)],
      [for (var i = 0; i < 300; i++) const NeedlePoint(7, -8)],
    ]);
    final flat = [for (final t in design.threads) ...positions(t)];

    setUp(() async {
      machine = FakeXystitchMachine()..canPack = true;
      await machine.open();
      link = XystitchLink(machine, timing: XystitchTiming.fast);
    });
    tearDown(() => link.dispose());

    void expectSewnOnce() {
      expect(machine.sewn, [for (final t in design.threads) positions(t)]);
      expect(machine.inSession, isFalse);
      expect(machine.tooSoon, isFalse);
    }

    test('gets the bytes in the specification', () {
      final block = packedBlocks(
        const [
          NeedlePoint(10, 0),
          NeedlePoint(12, 30),
          NeedlePoint(22, 1),
          NeedlePoint(24, 31),
        ],
        from: (0, 0),
      ).single;
      expect(block.stitches, 4);
      expect(
        hex(Xystitch.block(block.commands)),
        '01 0F C1 04 D0 13 FF C0 0F 03 F8 80 00 34 D4',
      );
      expect(
        hex(
          Xystitch.block([
            [Xystitch.stitches, 0],
          ]),
        ),
        '01 06 C1 00 65 B1',
      );
    });

    test('sews every stitch, in few blocks', () async {
      expect(await sewDesign(link, design), isTrue);
      expectSewnOnce();
      expect(machine.speeds, [50]);
      expect(machine.stops, [(1, 3), (2, 3), (3, 3)]);
      // 902 stitches, where 41 to a block would make 23 of them.
      expect(machine.packedBlocks, lessThan(8));
      expect(machine.enquiries, 0);
    });

    test('sews any stitches there can be', () async {
      final random = Random(7);
      for (final far in [0, 1, 9, 100, 1300]) {
        int near(int v, int most) =>
            (v + random.nextInt(2 * far + 1) - far).clamp(-most, most);
        var x = 0, y = 0;
        final one = SewingDesign('one', [
          for (final count in [1, 255, 256, 700])
            [
              for (var i = 0; i < count; i++)
                NeedlePoint(
                  (x = near(x, 775)).toDouble(),
                  (y = near(y, 1300)).toDouble(),
                ),
            ],
        ]);
        machine.sewn.clear();
        machine.blockLengths.clear();
        expect(await sewDesign(link, one), isTrue);
        expect(machine.sewn, [for (final t in one.threads) positions(t)]);
        expect(machine.blockLengths.reduce(max), lessThanOrEqualTo(255));
      }
    });

    test('never sews a block twice, whatever gets lost', () async {
      var n = 0;
      bool sometimes(Object _) => ++n % 5 == 0;
      machine.loseBlock = sometimes;
      machine.loseReply = sometimes;
      machine.damageReply = sometimes;
      expect(await sewDesign(link, design), isTrue);
      expectSewnOnce();
    });

    test('is found out about though the answer is damaged', () async {
      var n = 0;
      machine.damageReply = (code) => code == Xystitch.nack && ++n == 1;
      expect(await sewDesign(link, design), isTrue);
      expectSewnOnce();
      expect(machine.packedBlocks, greaterThan(0));
    });

    test('says how far it is in the middle of a block', () async {
      machine.stitching = const Duration(milliseconds: 2);
      final seen = <int>[];
      expect(
        await sewDesign(link, design, onProgress: (p) => seen.add(p.sewn)),
        isTrue,
      );
      expectSewnOnce();
      expect(seen.length, greaterThan(machine.blockLengths.length));
      expect(seen, orderedEquals([...seen]..sort()));
      expect(seen.last, flat.length);
    });

    test('goes on from another stitch', () async {
      machine.stitching = const Duration(milliseconds: 1);
      var pause = false;
      int? chosen;
      final moves = [450, 602, 20];
      final rests = <int>[];
      final complete = await sewDesign(
        link,
        design,
        onProgress: (p) {
          if (p.sewn > 100 && rests.isEmpty) pause = true;
        },
        control: JobControl(
          pauseRequested: () => pause,
          stitchRequested: () => chosen,
          onPaused: (sewn) {
            if (chosen != null) return;
            rests.add(sewn!);
            chosen = moves.removeAt(0);
          },
          onMoved: (_) {
            if (moves.isEmpty) {
              pause = false;
            } else {
              chosen = moves.removeAt(0);
            }
          },
          onResumed: () => chosen = null,
        ),
      );
      expect(complete, isTrue);
      expect(machine.seeks, [flat[449], flat[601], flat[19]]);
      expect(
        [for (final t in machine.sewn) ...t],
        [...flat.take(rests.single), ...flat.skip(19)],
      );
    });

    test('starts in the middle of a thread', () async {
      var pause = true;
      final complete = await sewDesign(
        link,
        design,
        startPaused: true,
        control: JobControl(
          pauseRequested: () => pause,
          stitchRequested: () => pause ? 333 : null,
          onMoved: (_) => pause = false,
        ),
      );
      expect(complete, isTrue);
      expect([for (final t in machine.sewn) ...t], flat.skip(332));
    });

    test('older ones are sent them one by one', () async {
      machine.canPack = false;
      expect(await sewDesign(link, design), isTrue);
      expectSewnOnce();
      expect(machine.packedBlocks, 0);
      expect(machine.blockLengths, contains(252));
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
