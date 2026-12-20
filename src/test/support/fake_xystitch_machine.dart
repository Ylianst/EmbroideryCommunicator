import 'dart:async';
import 'dart:typed_data';

import 'package:embroidery_communicator/protocol/xystitch/xystitch_block.dart';

import 'fake_machine.dart';

/// [FakeMachine] with the xystitch protocol beside the old one, sharing the
/// port the way the firmware does: a session starts with a byte the old
/// protocol does not know and has the port until it ends.
///
/// With [takesAhead] it is V5.03: it lays down what comes and sews nothing
/// until a `stop` or `finish` is met. Otherwise it is V5.02, one block at a
/// time.
class FakeXystitchMachine extends FakeMachine {
  FakeXystitchMachine() {
    // The sewing machine, not the module, is on the line.
    memory[0x57FF80] = 0xB4;
    memory[0x57FF81] = 0xA5;
    // The handshake after a change of rate puts the module on the line, as
    // the real one does, and the module does not know the protocol.
    onCommand = (command) {
      if (command == 'TrMEYQ' || command == 'YQ') _moduleOnLine = true;
      if (command == 'TrME') _moduleOnLine = false;
    };
  }

  bool _moduleOnLine = false;

  int hoopWidth = 1550;
  int hoopHeight = 2600;

  /// False for firmware before 5.02.
  bool supported = true;
  bool takesAhead = true;

  /// Whether it knows `pause` and `resume`, as V5.05 does.
  bool canPause = true;

  /// Whether it knows `seek` and `where`, as V5.06 does.
  bool canSeek = true;

  /// How long it takes to move the hoop for a `seek`.
  Duration moving = Duration.zero;

  /// How long V5.03 takes over each block it sews.
  Duration? sewing;

  /// Blocks laid down at once before there is no more room.
  int store = 1 << 30;

  /// Ends the session with this text instead of carrying the block out.
  String? Function(int sequence)? abortWith;

  /// Finishes a `stop` block; null finishes it at once, as if the button had
  /// been held straight away.
  Future<void> Function(int thread)? button;

  /// Replies not sent, or sent damaged: called with every reply's code.
  bool Function(int code)? loseReply;
  bool Function(int code)? damageReply;

  /// Blocks that never arrive. Enquiries are not offered.
  bool Function(List<int> block)? loseBlock;

  /// Answers to the next blocks instead of taking them.
  final List<int> nacks = [];

  /// Where the needle went down, by thread.
  final List<List<(int, int)>> sewn = [];
  final List<int> speeds = [];
  final List<(int, int)> stops = [];
  final List<int> blockLengths = [];
  final List<int> baudOfBlocks = [];
  int sessions = 0;
  int enquiries = 0;
  int halts = 0;

  /// The blocks it was told to pause or resume with, and whether it is paused.
  final List<int> pauses = [];
  Completer<void>? _pause;
  bool get paused => _pause != null;

  /// Where `seek` took the hoop, and the stitches sewn since the last.
  final List<(int, int)> seeks = [];
  int _sewnSince = 0;

  /// Goes up when what was laid down is forgotten.
  int _epoch = 0;

  /// A block sent before the last one was answered spoils both on the real
  /// machine.
  bool tooSoon = false;
  bool _unanswered = false;

  bool inSession = false;
  int _sequence = 0;
  bool _busy = false;
  final List<Uint8List> _laid = [];
  int _taken = 0;
  int _done = 0;
  int _x = 0;
  int _y = 0;

  void _reply(int code, List<int> body) {
    _unanswered = false;
    if (!isOpen || (loseReply?.call(code) ?? false)) return;
    final out = [code, body.length + 4, ...body];
    final sum = Xystitch.crc(out);
    out.addAll([sum >> 8, sum & 0xFF]);
    if (damageReply?.call(code) ?? false) out[2] ^= 0xFF;
    emitBytes(out);
  }

  void _abort(String text) {
    inSession = false;
    _reply(Xystitch.status, [Xystitch.statusAborted, ...text.codeUnits]);
  }

  @override
  Future<void> send(Uint8List data) async {
    if (!inSession && data[0] != 1) return super.send(data);
    if (!supported || _moduleOnLine) {
      emitBytes(List.filled(data.length, 0x51));
      return;
    }
    final length = data.length;
    if (length != data[1] ||
        Xystitch.crc(data, length - 2) !=
            (data[length - 2] << 8 | data[length - 1])) {
      throw StateError('Bad block: $data');
    }
    if (data[0] == 0) {
      enquiries++;
      if (inSession && takesAhead) {
        _answer(
          _busy || _taken != _done ? Xystitch.received : Xystitch.done,
          room: !_busy,
        );
      } else if (inSession) {
        _reply(_busy ? Xystitch.received : Xystitch.done, [_sequence]);
      }
      return;
    }
    if (loseBlock?.call(data) ?? false) return;
    if (takesAhead && data[2] >= Xystitch.pause) {
      if (_unanswered) tooSoon = true;
      _unanswered = true;
      // Not before send() is over, like any answer on a real line.
      unawaited(Future(() => _steer(data)));
      return;
    }
    if (_unanswered) tooSoon = true;
    if (takesAhead && data[2] == Xystitch.halt) {
      halts++;
      _busy = false;
      _abort(
        inSession ? 'Stopped by the computer' : 'No session: send start first',
      );
      return;
    }
    if (data[2] >= Xystitch.pause) {
      _reply(Xystitch.nack, [Xystitch.nackCommand, _sequence]);
      return;
    }
    if (_busy) {
      _reply(Xystitch.nack, [Xystitch.nackBusy, _sequence]);
      return;
    }
    if (nacks.isNotEmpty) {
      _reply(Xystitch.nack, [nacks.removeAt(0), _sequence]);
      return;
    }
    baudOfBlocks.add(baudRate);
    blockLengths.add(length);
    if (takesAhead) {
      _lay(data);
    } else {
      await _take(data);
    }
  }

  void _steer(Uint8List data) {
    final command = data[2];
    final newer = command == Xystitch.seek || command == Xystitch.where;
    if (!canPause || newer && !canSeek) {
      _reply(Xystitch.nack, [Xystitch.nackCommand, _sequence]);
      return;
    }
    if (command == Xystitch.where) {
      _reply(Xystitch.whereabouts, [
        for (var shift = 24; shift >= 0; shift -= 8) _sewnSince >> shift & 0xFF,
      ]);
      return;
    }
    if (command == Xystitch.seek) {
      unawaited(_seek(ByteData.sublistView(data)));
      return;
    }
    pauses.add(command);
    if (command == Xystitch.pause) {
      if (_pause == null) _say(Xystitch.statusPausing, 'Pausing');
      _pause ??= Completer<void>();
      _say(Xystitch.statusPaused, 'Paused by the computer');
    } else {
      _say(Xystitch.statusResumed, 'Going on');
      _pause?.complete();
      _pause = null;
    }
  }

  Future<void> _seek(ByteData block) async {
    if (_pause == null) {
      _reply(Xystitch.nack, [Xystitch.nackBusy, _sequence]);
      return;
    }
    _say(Xystitch.statusMoving, 'Moving the hoop');
    _epoch++;
    _laid.clear();
    _busy = false;
    _sewnSince = 0;
    if (_done != _taken) {
      _done = _taken;
      _answer(Xystitch.done, room: false);
    }
    await Future<void>.delayed(moving);
    seeks.add((block.getInt16(3), block.getInt16(5)));
    if (inSession) _say(Xystitch.statusPaused, 'Paused by the computer');
  }

  void _answer(int code, {required bool room}) => _reply(code, [
    (code == Xystitch.done ? _done : _taken) & 0xFF,
    room ? 1 : 0,
    _done >> 8 & 0xFF,
    _done & 0xFF,
  ]);

  void _lay(Uint8List data) {
    final starting = data[2] == Xystitch.start;
    if (starting) {
      _taken = _done = _sewnSince = 0;
      _pause = null;
      _epoch++;
      _laid.clear();
    } else {
      if (!inSession) {
        _abort('No session: send start first');
        return;
      }
      _taken++;
    }
    _sequence = _taken & 0xFF;
    inSession = true;
    final abort = abortWith?.call(_sequence);
    final waits =
        starting || data[2] == Xystitch.stop || data[2] == Xystitch.finish;
    final full = _laid.length + 1 >= store;
    _busy = waits || full;
    _answer(Xystitch.received, room: !_busy);
    if (abort != null) {
      _busy = false;
      _abort(abort);
      return;
    }
    if (!waits) _laid.add(data);
    // Carried out after send() has returned, as on a real line.
    if (_busy) unawaited(Future(() => _sewLaid(waits ? data : null)));
  }

  Future<void> _sewLaid(Uint8List? then) async {
    final epoch = _epoch;
    for (final block in _laid.toList()) {
      if (sewing != null) await Future<void>.delayed(sewing!);
      while (_pause != null) {
        await _pause!.future;
      }
      if (!inSession || epoch != _epoch) return;
      await _commands(block);
      _done++;
      _answer(Xystitch.done, room: false);
    }
    _laid.clear();
    if (then == null) {
      _busy = false;
      _answer(Xystitch.received, room: true);
      return;
    }
    final hoop = await _commands(then);
    if (hoop == null || epoch != _epoch) return;
    _busy = false;
    if (hoop.isNotEmpty) {
      _reply(Xystitch.done, [0, ...hoop]);
    } else {
      _done++;
      _answer(Xystitch.done, room: inSession);
    }
  }

  Future<void> _take(Uint8List data) async {
    final starting = data[2] == Xystitch.start;
    if (!inSession && !starting) {
      _abort('No session: send start first');
      return;
    }
    _sequence = starting ? 0 : (_sequence + 1) & 0xFF;
    final sequence = _sequence;
    inSession = true;
    _busy = true;
    _reply(Xystitch.received, [sequence]);
    final abort = abortWith?.call(sequence);
    if (abort != null) {
      _busy = false;
      _abort(abort);
      return;
    }
    // Carried out after send() has returned, as on a real line.
    unawaited(Future(() => _carryOut(data, sequence)));
  }

  Future<void> _carryOut(Uint8List data, int sequence) async {
    final extra = await _commands(data);
    if (extra == null) return;
    _busy = false;
    _reply(Xystitch.done, [sequence, ...extra]);
  }

  /// Returns what the completed-ack has besides the number, or null if the
  /// session ended before it was due.
  Future<List<int>?> _commands(Uint8List data) async {
    final view = ByteData.sublistView(data);
    final extra = <int>[];
    var at = 2;
    for (var n = 0; n < data[0]; n++) {
      switch (data[at]) {
        case Xystitch.start:
          sessions++;
          extra.addAll([
            5,
            hoopWidth >> 8,
            hoopWidth & 0xFF,
            hoopHeight >> 8,
            hoopHeight & 0xFF,
          ]);
        case Xystitch.moveXY:
          _x = view.getInt16(at + 1);
          _y = view.getInt16(at + 3);
        case Xystitch.stitch:
          sewn.last.add((_x, _y));
          _sewnSince++;
        case Xystitch.setSpeed:
          speeds.add(data[at + 1]);
        case Xystitch.stop:
          sewn.add([]);
          stops.add((data[at + 1], data[at + 2]));
          ask('Change the thread, then hold the reverse button until it sews');
          await button?.call(data[at + 1]);
          if (!inSession) return null;
        case Xystitch.finish:
          inSession = false;
      }
      at += 1 + (data[at] & 0x0F);
    }
    return extra;
  }

  /// Says what it is waiting for.
  void ask(String text) => _say(Xystitch.statusWaiting, text);

  void _say(int kind, String text) =>
      _reply(Xystitch.status, [kind, ...text.codeUnits]);

  /// "menu" on the machine's screen.
  void pressMenu() {
    _busy = false;
    _abort('Stopped at the machine');
  }
}
