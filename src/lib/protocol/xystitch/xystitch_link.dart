import 'dart:async';
import 'dart:math' as math;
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

  /// Between enquiries while a block is being carried out, which can take as
  /// long as the person at the machine does.
  final Duration askEvery;

  /// Between tries while the machine says it is busy, and for how long.
  final Duration busyAgain;
  final Duration busyLimit;

  const XystitchTiming({
    this.ack = const Duration(seconds: 2),
    this.askEvery = const Duration(seconds: 5),
    this.busyAgain = const Duration(milliseconds: 500),
    this.busyLimit = const Duration(seconds: 20),
  });

  static const fast = XystitchTiming(
    ack: Duration(milliseconds: 40),
    askEvery: Duration(milliseconds: 60),
    busyAgain: Duration(milliseconds: 5),
    busyLimit: Duration(milliseconds: 300),
  );
}

typedef _Reply = ({int code, Uint8List body});

/// The computer's end of a xystitch session: one block at a time, each sent
/// until it is known to have arrived and never twice once it has.
///
/// The transport must be free of the old protocol while this is in use.
class XystitchLink {
  XystitchLink(
    this._transport, {
    this.timing = const XystitchTiming(),
    this.onWaiting,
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

  late final StreamSubscription<Uint8List> _sub;
  final List<int> _pending = [];
  Completer<void>? _arrival;
  bool _closed = false;

  int? _sequence;
  bool _inSession = false;
  bool _delivered = false;
  Uint8List? _early;

  /// Bytes that came in and were not part of a reply.
  final List<int> _strays = [];

  bool get inSession => _inSession;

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
    while (true) {
      final reply = _frame();
      if (reply != null) return reply;
      if (_closed) throw const XystitchException(XystitchFailure.lost);
      final left = timeout - clock.elapsed;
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
    onWaiting?.call(text);
  }

  /// Sends [commands] as one block and waits until the machine has carried it
  /// out. Returns what its completed-ack holds after the block number.
  Future<Uint8List> run(List<List<int>> commands, {int tries = _tries}) async {
    final block = Xystitch.block(commands);
    final starting = commands.first.first == Xystitch.start;
    final last = _sequence;
    final sequence = starting || last == null ? 0 : (last + 1) & 0xFF;
    _delivered = false;
    _early = null;
    await _deliver(block, sequence, starting, tries);
    _delivered = true;
    _sequence = sequence;
    _inSession = true;
    return _finished(sequence, tries);
  }

  /// Until the machine is known to have the block. Was it the block that was
  /// lost, or the answer to it? Sending it twice would sew it twice, so that is
  /// asked first.
  Future<void> _deliver(
    Uint8List block,
    int sequence,
    bool starting,
    int tries,
  ) async {
    int? refusal;
    final busy = Stopwatch();
    for (var tried = 0; tried < tries; tried++) {
      await _send(block);
      var wait = timing.ack;
      var clock = Stopwatch()..start();
      var asked = false;
      var waitingOut = false;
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
        final number = body.isEmpty ? null : body[0];
        switch (reply.code) {
          case Xystitch.status:
            _status(body);
          case Xystitch.nack:
            refusal = number ?? 0;
            if (refusal != Xystitch.nackBusy) break listening;
            // It has this one, and the ack was what got lost.
            if (!starting && body.length > 1 && body[1] == sequence) return;
            // It is tidying up after the last job, or is still on an earlier
            // copy of this `start` and will say so by being done. Neither
            // counts as a failed try, for a while.
            busy.start();
            if (!waitingOut && busy.elapsed < timing.busyLimit) tried--;
            waitingOut = true;
            wait = timing.busyAgain;
            clock = Stopwatch()..start();
          default:
            if (number == sequence) {
              if (reply.code == Xystitch.done) _early = body;
              return;
            }
            if (asked) break listening; // it is still on the one before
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

  Future<Uint8List> _finished(int sequence, int tries) async {
    var silent = 0;
    while (true) {
      final early = _early;
      if (early != null) {
        _early = null;
        return Uint8List.sublistView(early, math.min(1, early.length));
      }
      final reply = await _receive(timing.askEvery);
      if (reply == null) {
        if (++silent > tries) {
          throw const XystitchException(XystitchFailure.lost);
        }
        await _send(Xystitch.block(const []));
        continue;
      }
      silent = 0;
      if (reply.code == Xystitch.status) {
        _status(reply.body);
      } else if (reply.code == Xystitch.done &&
          reply.body.isNotEmpty &&
          reply.body[0] == sequence) {
        _early = reply.body;
      }
    }
  }

  /// Opens a session. Returns the sewing field of the hoop on the machine, in
  /// 0.1 mm, or null if the reply that has it was lost.
  Future<({int width, int height})?> start() async {
    final body = await run(const [
      [Xystitch.start],
    ]);
    if (body.length < 5) return null;
    return (width: body[1] << 8 | body[2], height: body[3] << 8 | body[4]);
  }

  /// Ends the session, taking a lost answer for a yes: once the machine has
  /// carried `finish` out there is nobody left to repeat it, and a second one
  /// is told there is no session.
  Future<void> finish() async {
    try {
      await run(const [
        [Xystitch.finish],
      ], tries: 2);
    } on XystitchException catch (e) {
      final over =
          e.failure == XystitchFailure.aborted &&
          e.detail.startsWith('No session');
      final silent = e.failure == XystitchFailure.lost && _delivered;
      if (!over && !silent) rethrow;
    } finally {
      _inSession = false;
    }
  }
}
