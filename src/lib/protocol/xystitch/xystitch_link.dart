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

  /// Called when the machine has come to rest for [pauseRequested].
  void Function()? onPaused;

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

  /// The last the machine was told about pausing, and what it has answered.
  bool _canPause = false;
  bool _toldToPause = false;
  bool _pausing = false;
  bool _paused = false;
  final Stopwatch _sinceTold = Stopwatch();
  ({int width, int height})? _hoop;

  /// Bytes that came in and were not part of a reply.
  final List<int> _strays = [];

  bool get inSession => _inSession;

  /// Whether the machine takes blocks ahead of the sewing, and knows `halt`.
  bool get takesAhead => _takesAhead;

  /// Whether the machine can be paused: V5.05 and later.
  bool get canPause => _canPause;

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
          code == Xystitch.status) {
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
        _pausing = true;
        if (!_paused) {
          _paused = true;
          onPaused?.call();
        }
      case Xystitch.statusResumed:
        _pausing = _paused = false;
      default:
        onWaiting?.call(text);
    }
  }

  Future<void> _tellToPause(bool pause) async {
    _toldToPause = pause;
    _sinceTold
      ..reset()
      ..start();
    await _send(
      Xystitch.block([
        [pause ? Xystitch.pause : Xystitch.resume],
      ]),
    );
  }

  /// Passes on what [pauseRequested] says, again if there was no answer. Being
  /// told twice does the machine no harm.
  Future<void> _steer() async {
    if (!_canPause) return;
    final wanted = pauseRequested?.call() ?? false;
    final late = _sinceTold.elapsed;
    if (wanted != _toldToPause ||
        wanted != _pausing && late > timing.ack ||
        wanted && !_paused && late > timing.askEvery) {
      await _tellToPause(wanted);
    }
  }

  /// Firmware that cannot pause does not know the command. This one changes
  /// nothing in a machine that is not paused.
  Future<bool> _asksToResume() async {
    for (var tried = 0; tried < 2; tried++) {
      await _tellToPause(false);
      while (true) {
        final reply = await _receive(timing.ack - _sinceTold.elapsed);
        if (reply == null) break;
        if (reply.code == Xystitch.nack) return false;
        if (reply.code != Xystitch.status) {
          _note(reply);
        } else if (reply.body.isNotEmpty &&
            reply.body[0] == Xystitch.statusResumed) {
          return true;
        } else {
          _status(reply.body);
        }
      }
    }
    return false;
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

  /// Listens until [ready], asking now and then for a sign of life. Returns
  /// false if [stop] says so first.
  Future<bool> _until(
    bool Function() ready, [
    bool Function()? stop,
    int tries = _tries,
  ]) async {
    var silent = 0;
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
        continue;
      }
      silent = 0;
      clock.reset();
      if (reply.code == Xystitch.status) {
        _status(reply.body);
      } else if (reply.code != Xystitch.nack) {
        _note(reply);
        if (reply.code == Xystitch.done) _started = true;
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
    _canPause = _pausing = _paused = false;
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
    if (_takesAhead) _canPause = await _asksToResume();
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
