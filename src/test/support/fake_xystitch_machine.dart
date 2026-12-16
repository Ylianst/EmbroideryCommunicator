import 'dart:async';
import 'dart:typed_data';

import 'package:embroidery_communicator/protocol/xystitch/xystitch_block.dart';

import 'fake_machine.dart';

/// [FakeMachine] with V5.02's xystitch protocol beside the old one, sharing the
/// port the way the firmware does: a session starts with a byte the old
/// protocol does not know and has the port until it ends.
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

  bool inSession = false;
  int _sequence = 0;
  bool _busy = false;
  int _x = 0;
  int _y = 0;

  void _reply(int code, List<int> body) {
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
      if (inSession) {
        _reply(_busy ? Xystitch.received : Xystitch.done, [_sequence]);
      }
      return;
    }
    if (loseBlock?.call(data) ?? false) return;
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
    await _take(data);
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
        case Xystitch.setSpeed:
          speeds.add(data[at + 1]);
        case Xystitch.stop:
          sewn.add([]);
          stops.add((data[at + 1], data[at + 2]));
          _reply(Xystitch.status, [
            0,
            ...'Change the thread, then hold the reverse button until it sews'
                .codeUnits,
          ]);
          await button?.call(data[at + 1]);
          if (!inSession) return;
        case Xystitch.finish:
          inSession = false;
      }
      at += 1 + (data[at] & 0x0F);
    }
    _busy = false;
    _reply(Xystitch.done, [sequence, ...extra]);
  }

  /// "menu" on the machine's screen.
  void pressMenu() {
    _busy = false;
    _abort('Stopped at the machine');
  }
}
