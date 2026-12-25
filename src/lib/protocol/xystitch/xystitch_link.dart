import 'dart:async';
import 'dart:typed_data';

import '../../transport/transport.dart';
import 'xystitch_block.dart';

enum XystitchFailure {
  /// Nothing came back to `start`.
  noAnswer,

  /// The machine is there, but its firmware has no xystitch protocol.
  notSupported,

  /// It was answering and has stopped.
  lost,

  /// A block was refused for the reason in [XystitchException.detail].
  refused,

  /// The machine ended the session and said why in [XystitchException.detail].
  aborted,

  /// The design is bigger than the hoop on the machine.
  doesNotFit,

  /// The firmware cannot begin anywhere but at the first stitch.
  cannotSeek,
}

class XystitchException implements Exception {
  final XystitchFailure failure;
  final String detail;
  const XystitchException(this.failure, [this.detail = '']);

  @override
  String toString() => 'XystitchException(${failure.name}, $detail)';
}

/// How long to wait for what, as the protocol suggests.
class XystitchTiming {
  /// For the received-ack of a block.
  final Duration ack;

  /// For an answer overtaken by one about an earlier block.
  final Duration straggler;

  /// Between enquiries while the machine is sewing, or is waiting for the
  /// person at it, who can take any time.
  final Duration askEvery;

  /// How soon a request to stop or to pause is noticed.
  final Duration lookEvery;

  /// For the rest of a reply that has begun to come in.
  final Duration rest;

  /// Between tries while the machine says it is busy, and for how long.
  final Duration busyAgain;
  final Duration busyLimit;

  const XystitchTiming({
    this.ack = const Duration(seconds: 2),
    this.straggler = const Duration(milliseconds: 500),
    this.askEvery = const Duration(seconds: 5),
    this.lookEvery = const Duration(milliseconds: 100),
    this.rest = const Duration(milliseconds: 100),
    this.busyAgain = const Duration(milliseconds: 500),
    this.busyLimit = const Duration(seconds: 20),
  });

  static const fast = XystitchTiming(
    ack: Duration(milliseconds: 40),
    straggler: Duration(milliseconds: 20),
    askEvery: Duration(milliseconds: 60),
    lookEvery: Duration(milliseconds: 5),
    rest: Duration(milliseconds: 10),
    busyAgain: Duration(milliseconds: 5),
    busyLimit: Duration(milliseconds: 300),
  );
}

typedef _Reply = ({int code, Uint8List body});

/// The computer's end of a xystitch session. One block at a time is on its way,
/// sent until it is known to have arrived and never again once it has.
///
/// From V5.03 the machine takes blocks ahead of the sewing, and says with each
/// answer whether it has room for another. It sews a thread without a pause
/// only if it is given all of it that way. V5.02 takes the next block when it
/// has sewn the last.
///
/// The transport must be free of the old protocol while this is in use.
class XystitchLink {
  XystitchLink(
    this._transport, {
    this.timing = const XystitchTiming(),
    this.onWaiting,
    this.onFinished,
  }) {
    _sub = _transport.incoming.listen(
      (data) {
        _pending.addAll(data);
        _wake();
      },
      onError: (Object _) => _close(),
      onDone: _close,
    );
  }

  static const _tries = 5;

  final Transport _transport;
  final XystitchTiming timing;

  /// Called with what the machine wants somebody to do, when it is waiting.
  final void Function(String text)? onWaiting;

  /// Called with how many blocks after `start` have been carried out.
  void Function(int blocks)? onFinished;

  /// Whether the machine is to stand still. Looked at while waiting for it.
  bool Function()? pauseRequested;

  /// Called when the machine has come to rest for [pauseRequested], with how
  /// many stitches it has sewn since the session began or the last [seek], or
  /// null if it cannot say.
  void Function(int? sewn)? onPaused;

  /// Called when it goes on after that.
  void Function()? onResumed;

  /// Called now and then while the machine sews, with how many stitches it has
  /// sewn since the session began or the last [seek]. Only if it [canPack]: a
  /// block is then sewn for so long that [onFinished] says little.
  void Function(int stitches)? onSewn;

  late final StreamSubscription<Uint8List> _sub;
  final List<int> _pending = [];
  Completer<void>? _arrival;
  bool _closed = false;

  /// Blocks the machine has accepted since `start`, and how many of those it
  /// has carried out.
  int _taken = 0;
  int _finished = 0;
  bool _room = false;
  bool _takesAhead = false;
  bool _inSession = false;
  bool _started = false;

  bool _canPause = false;
  bool _canSeek = false;
  bool _canPack = false;

  /// What the machine last said about pausing, and whether [onPaused] has been
  /// told of it.
  bool _pausing = false;
  bool _paused = false;
  bool _located = false;
  final Stopwatch _sincePause = Stopwatch();
  ({int width, int height})? _hoop;

  /// Bytes that came in and were not part of a reply.
  final List<int> _strays = [];

  bool get inSession => _inSession;

  /// Whether the machine takes blocks ahead of the sewing, and knows `halt`.
  bool get takesAhead => _takesAhead;

  /// Whether the machine can be paused: V5.05 and later.
  bool get canPause => _canPause;

  /// Whether it can go on from another stitch: V5.06 and later.
  bool get canSeek => _canSeek;

  /// Whether it takes packed stitches: V5.08 and later.
  bool get canPack => _canPack;

  /// Whether the machine stands still until it is told to go on.
  bool get paused => _paused;

  /// Blocks the machine has accepted since `start`, which is not one of them.
  int get taken => _taken;

  Future<void> dispose() => _sub.cancel();

  void _close() {
    _closed = true;
    _wake();
  }

  void _wake() {
    final arrival = _arrival;
    _arrival = null;
    arrival?.complete();
  }

  /// The next whole reply in what has arrived, throwing away anything else.
  _Reply? _frame() {
    while (_pending.isNotEmpty) {
      final code = _pending[0];
      if (code == Xystitch.done ||
          code == Xystitch.received ||
          code == Xystitch.nack ||
          code == Xystitch.status ||
          code == Xystitch.whereabouts) {
        if (_pending.length < 2) return null;
        final length = _pending[1];
        if (length >= 4 && length <= Xystitch.maxReply) {
          if (_pending.length < length) return null;
          final sum = _pending[length - 2] << 8 | _pending[length - 1];
          if (Xystitch.crc(_pending, length - 2) == sum) {
            final body = Uint8List.fromList(_pending.sublist(2, length - 2));
            _pending.removeRange(0, length);
            return (code: code, body: body);
          }
        }
      }
      _strays.add(_pending.removeAt(0));
    }
    return null;
  }

  /// One reply, or null if [timeout] passes without one.
  Future<_Reply?> _receive(Duration timeout) async {
    final clock = Stopwatch()..start();
    final quiet = Stopwatch()..start();
    var had = _pending.length;
    while (true) {
      final reply = _frame();
      if (reply != null) return reply;
      if (_closed) throw const XystitchException(XystitchFailure.lost);
      if (_pending.length != had) {
        had = _pending.length;
        quiet.reset();
      }
      var left = timeout - clock.elapsed;
      // One that is coming in is let finish: at 19200 baud that takes up to
      // 35 ms, and what the machine says is said once.
      if (_pending.isNotEmpty && left < timing.rest - quiet.elapsed) {
        left = timing.rest - quiet.elapsed;
      }
      if (left <= Duration.zero) {
        // Half a reply that never finished is of no further use.
        _strays.addAll(_pending);
        _pending.clear();
        return null;
      }
      final arrival = _arrival = Completer<void>();
      await arrival.future.timeout(left, onTimeout: () {});
      _arrival = null;
    }
  }

  Future<void> _send(Uint8List block) async {
    try {
      await _transport.send(block);
    } catch (_) {
      throw const XystitchException(XystitchFailure.lost);
    }
  }

  void _status(Uint8List body) {
    final text = body.length < 2 ? '' : String.fromCharCodes(body, 1);
    if (body.isNotEmpty && body[0] == Xystitch.statusAborted) {
      _inSession = false;
      throw XystitchException(XystitchFailure.aborted, text);
    }
    switch (body.isEmpty ? Xystitch.statusWaiting : body[0]) {
      case Xystitch.statusPausing:
        _pausing = true;
      case Xystitch.statusPaused:
        _pausing = _paused = true;
      case Xystitch.statusMoving:
        _paused = false;
      case Xystitch.statusResumed:
        final was = _pausing;
        _pausing = _paused = _located = false;
        if (was) onResumed?.call();
      default:
        onWaiting?.call(text);
    }
  }

  /// Sends one of the commands that are not numbered, and returns the answer
  /// to it: the first reply [answers] takes. A nack is also an answer if the
  /// command is not known. Returns null if there is none after [tries].
  ///
  /// Nothing else is sent before the answer has come, because the machine can
  /// only take in one block at a time. All of these do no harm twice.
  Future<_Reply?> _ask(
    List<int> command,
    bool Function(_Reply) answers, {
    int tries = _tries,
  }) async {
    final block = Xystitch.block([command]);
    for (var tried = 0; tried < tries; tried++) {
      await _send(block);
      final clock = Stopwatch()..start();
      while (true) {
        final reply = await _receive(timing.ack - clock.elapsed);
        if (reply == null) break;
        if (reply.code == Xystitch.status) {
          _status(reply.body);
        } else if (reply.code == Xystitch.received ||
            reply.code == Xystitch.done) {
          _note(reply);
          if (reply.code == Xystitch.done) _started = true;
        } else if (reply.code == Xystitch.nack) {
          final why = reply.body.isEmpty ? 0 : reply.body[0];
          if (why == Xystitch.nackCommand || answers(reply)) return reply;
          break; // it was damaged, or came too soon
        }
        if (answers(reply)) return reply;
      }
    }
    return null;
  }

  static bool Function(_Reply) _says(Set<int> kinds) =>
      (reply) =>
          reply.code == Xystitch.status &&
          reply.body.isNotEmpty &&
          kinds.contains(reply.body[0]);

  /// Passes on what [pauseRequested] says.
  Future<void> _steer() async {
    if (!_canPause) return;
    final wanted = pauseRequested?.call() ?? false;
    final overdue = _sincePause.elapsed > timing.askEvery;
    if (wanted && (!_pausing || !_paused && overdue)) {
      _sincePause
        ..reset()
        ..start();
      final answer = await _ask(const [
        Xystitch.pause,
      ], _says({Xystitch.statusPausing, Xystitch.statusPaused}));
      if (answer == null) throw const XystitchException(XystitchFailure.lost);
    } else if (!wanted && _pausing) {
      await _resume();
    }
    if (_paused && !_located) {
      _located = true;
      onPaused?.call(_canSeek ? await _where() : null);
    }
  }

  Future<void> _resume() async {
    final answer = await _ask(const [
      Xystitch.resume,
    ], _says({Xystitch.statusResumed}));
    if (answer == null) throw const XystitchException(XystitchFailure.lost);
  }

  Future<int?> _where({int tries = _tries}) async {
    final answer = await _ask(
      const [Xystitch.where],
      (reply) => reply.code == Xystitch.whereabouts && reply.body.length >= 4,
      tries: tries,
    );
    if (answer?.code != Xystitch.whereabouts) return null;
    return ByteData.sublistView(answer!.body).getUint32(0);
  }

  /// A `stitches` of none is refused by every machine and changes nothing, but
  /// one that knows the command finds fault with the number.
  Future<bool> _packs() async {
    bool refused(_Reply reply) =>
        reply.code == Xystitch.nack &&
        reply.body.isNotEmpty &&
        reply.body[0] == Xystitch.nackParameter;
    final answer = await _ask(const [Xystitch.stitches, 0], refused, tries: 2);
    return answer != null && refused(answer);
  }

  /// Has a paused machine forget what it has not sewn and take the hoop to
  /// [x], [y]. Returns once it stands there, or false if [stop] says so first.
  Future<bool> seek(int x, int y, {bool Function()? stop}) async {
    // What was sent before is over with, and says nothing about progress.
    _finished = _taken;
    _paused = false;
    final answer = await _ask(
      Xystitch.seekTo(x, y),
      _says({Xystitch.statusMoving}),
    );
    if (answer == null || answer.code == Xystitch.nack) {
      throw const XystitchException(XystitchFailure.lost);
    }
    _pausing = true;
    _sincePause
      ..reset()
      ..start();
    if (!await _until(() => _paused, stop)) return false;
    _room = true;
    return true;
  }

  /// What a received-ack or a completed-ack says.
  void _note(_Reply reply) {
    final body = reply.body;
    final done = reply.code == Xystitch.done;
    final was = _finished;
    if (done && body.length == 6) {
      // The one to `start`.
      _hoop = (width: body[2] << 8 | body[3], height: body[4] << 8 | body[5]);
      _room = true;
    } else if (body.length >= 4) {
      _takesAhead = true;
      _room = body[1] != 0;
      // Never back, whatever order two of them were made in.
      final ahead = ((body[2] << 8 | body[3]) - _finished) & 0xFFFF;
      if (ahead <= _taken - _finished) _finished += ahead;
    } else {
      _room = done;
      if (done && body.isNotEmpty && body[0] == _taken & 0xFF) {
        _finished = _taken;
      }
    }
    if (_finished != was) onFinished?.call(_finished);
  }

  /// Sends [commands] as one block as soon as there is room for it, and returns
  /// when the machine has it, which is not to say that it has been sewn.
  ///
  /// Returns false, having sent nothing, if [stop] says so first.
  Future<bool> put(List<List<int>> commands, {bool Function()? stop}) async {
    if (!await _until(() => _room, stop)) return false;
    await _deliver(Xystitch.block(commands), _taken + 1);
    return true;
  }

  /// Listens, and passes on what [pauseRequested] says, until [ready].
  Future<void> listen(bool Function() ready) => _until(ready);

  /// Listens until [ready], asking now and then for a sign of life. Returns
  /// false if [stop] says so first.
  Future<bool> _until(
    bool Function() ready, [
    bool Function()? stop,
    int tries = _tries,
  ]) async {
    var silent = 0;
    var asked = false;
    final clock = Stopwatch()..start();
    while (true) {
      if (stop?.call() ?? false) return false;
      await _steer();
      if (ready()) return true;
      final reply = await _receive(
        stop == null && pauseRequested == null
            ? timing.askEvery
            : timing.lookEvery,
      );
      if (reply == null) {
        if (clock.elapsed < timing.askEvery) continue;
        clock.reset();
        if (++silent > tries) {
          throw const XystitchException(XystitchFailure.lost);
        }
        await _send(Xystitch.block(const []));
        asked = true;
        continue;
      }
      silent = 0;
      clock.reset();
      if (reply.code == Xystitch.status) {
        _status(reply.body);
      } else if (reply.code == Xystitch.received ||
          reply.code == Xystitch.done) {
        _note(reply);
        if (reply.code == Xystitch.done) _started = true;
        // One thing at a time: not before the enquiry has been answered.
        if (asked && _canPack && onSewn != null && _finished < _taken) {
          final sewn = await _where(tries: 1);
          if (sewn != null) onSewn?.call(sewn);
        }
        asked = false;
      }
    }
  }

  /// Until the machine is known to have the block. Was it the block that was
  /// lost, or the answer to it? Sending it twice would sew it twice, so that is
  /// asked first.
  Future<void> _deliver(
    Uint8List block,
    int number, {
    bool starting = false,
    int tries = _tries,
  }) async {
    final sequence = number & 0xFF;
    int? refusal;
    final busy = Stopwatch();
    for (var tried = 0; tried < tries; tried++) {
      await _send(block);
      var wait = timing.ack;
      var clock = Stopwatch()..start();
      var asked = false;
      var waitingOut = false;
      var behind = false;
      listening:
      while (true) {
        final reply = await _receive(wait - clock.elapsed);
        if (reply == null) {
          if (asked || starting || waitingOut) break; // send it again
          asked = true;
          await _send(Xystitch.block(const []));
          clock = Stopwatch()..start();
          continue;
        }
        final body = reply.body;
        switch (reply.code) {
          case Xystitch.status:
            _status(body);
          case Xystitch.whereabouts:
            break; // an answer that was no longer waited for
          case Xystitch.nack:
            refusal = body.isEmpty ? 0 : body[0];
            if (refusal != Xystitch.nackBusy) break listening;
            // It has this one, and the ack was what got lost.
            if (!starting && body.length > 1 && body[1] == sequence) {
              _taken = number;
              return;
            }
            // It is tidying up after the last job, or is still on an earlier
            // copy of this `start` and will say so by being done. Neither
            // counts as a failed try, for a while.
            busy.start();
            if (!waitingOut && busy.elapsed < timing.busyLimit) tried--;
            waitingOut = true;
            wait = timing.busyAgain;
            clock = Stopwatch()..start();
          default:
            final arrived = body.isNotEmpty && body[0] == sequence;
            if (arrived) _taken = number;
            _note(reply);
            if (arrived) {
              if (starting && reply.code == Xystitch.done) _started = true;
              return;
            }
            // It does not have it -- unless this is only about an earlier block
            // that was sewn just now, and the answer is still to come.
            if (asked && !behind) {
              behind = true;
              wait = timing.straggler;
              clock = Stopwatch()..start();
            }
        }
      }
    }
    if (refusal != null) {
      throw XystitchException(XystitchFailure.refused, '$refusal');
    }
    throw XystitchException(
      !starting
          ? XystitchFailure.lost
          // The old protocol answers what it does not know with a Q.
          : _strays.contains(0x51)
          ? XystitchFailure.notSupported
          : XystitchFailure.noAnswer,
    );
  }

  /// Opens a session. Returns the sewing field of the hoop on the machine, in
  /// 0.1 mm, or null if the reply that has it was lost.
  Future<({int width, int height})?> start() async {
    _taken = _finished = 0;
    _room = _takesAhead = _started = false;
    _canPause = _canSeek = _canPack = _pausing = _paused = _located = false;
    _hoop = null;
    await _deliver(
      Xystitch.block(const [
        [Xystitch.start],
      ]),
      0,
      starting: true,
    );
    _inSession = true;
    await _until(() => _started);
    if (_takesAhead) {
      // Firmware that cannot pause does not know the command. This one changes
      // nothing in a machine that is not paused, and nor does the next.
      final answer = await _ask(
        const [Xystitch.resume],
        _says({Xystitch.statusResumed}),
        tries: 2,
      );
      _canPause = answer?.code == Xystitch.status;
      if (_canPause) _canSeek = await _where(tries: 2) != null;
      if (_canSeek) _canPack = await _packs();
    }
    _room = true;
    return _hoop;
  }

  /// Ends the session once everything is sewn, taking a lost answer for a yes:
  /// once the machine has carried `finish` out there is nobody left to repeat
  /// it, and a second one is told there is no session.
  ///
  /// Returns false, with the session still open, if [stop] says so first.
  Future<bool> finish({bool Function()? stop}) async {
    var delivered = false;
    var over = true;
    try {
      if (!await _until(() => _room, stop)) return over = false;
      await _deliver(
        Xystitch.block(const [
          [Xystitch.finish],
        ]),
        _taken + 1,
        tries: 2,
      );
      delivered = true;
      return over = await _until(() => _finished == _taken, stop, 2);
    } on XystitchException catch (e) {
      final gone =
          e.failure == XystitchFailure.aborted &&
          e.detail.startsWith('No session');
      final silent = e.failure == XystitchFailure.lost && delivered;
      if (!gone && !silent) rethrow;
      return true;
    } finally {
      if (over) _inSession = false;
    }
  }

  /// Ends the session without sewing the rest. The machine finishes the stitch
  /// it is making, and answers by saying that it has stopped.
  Future<void> halt() async {
    final block = Xystitch.block(const [
      [Xystitch.halt],
    ]);
    for (var tried = 0; tried < _tries; tried++) {
      await _send(block);
      final clock = Stopwatch()..start();
      while (true) {
        final reply = await _receive(timing.ack - clock.elapsed);
        if (reply == null) break;
        if (reply.code == Xystitch.status &&
            reply.body.isNotEmpty &&
            reply.body[0] == Xystitch.statusAborted) {
          _inSession = false;
          return;
        }
        // What was sewn up to the end still counts.
        if (reply.code == Xystitch.received || reply.code == Xystitch.done) {
          _note(reply);
        }
      }
    }
    throw const XystitchException(XystitchFailure.lost);
  }
}
