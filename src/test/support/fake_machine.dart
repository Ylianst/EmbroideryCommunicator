import 'dart:async';
import 'dart:typed_data';

import 'package:embroidery_communicator/transport/transport.dart';

/// An in-memory fake of the embroidery machine's serial behavior, used to test
/// [Transport] consumers without hardware.
///
/// It echoes every received character (like the real machine echoes software),
/// recognizes the R/N/W/L/PS commands plus the RF?/TrMEYQ/TrME handshakes, and
/// serves reads/writes from a sparse memory map so round-trips are consistent.
class FakeMachine implements Transport {
  final Map<int, int> memory = {};

  final StreamController<Uint8List> _incoming =
      StreamController<Uint8List>.broadcast();
  bool _open = false;
  int baudRate = 19200;

  /// BIOS version byte reported by the 'V' command (0x0C = v3, 0x0B = v2).
  int biosVersion = 0x0C;

  /// The status word the function register (0xFFFED0) reads back with after
  /// [function] was written to it. Null, or returning null, means 0x0002:
  /// done. A firmware that does not know a function leaves 0x0001 there.
  int? Function(int function)? functionStatus;

  /// Refuse whatever is first asked of the module after its session is opened,
  /// unless that is a protocol reset. A real 180 with a 1.48 module fails the
  /// first read there; how it goes wrong on the wire has not been captured.
  bool moduleNeedsReset = false;
  bool _resetPending = false;

  /// Called with every complete command before it is answered.
  void Function(String command)? onCommand;

  /// Every function written to the register, in order.
  final List<int> functionLog = [];

  /// Optional cap for incomplete `N` read responses.
  int? largeReadByteLimit;

  /// Drop a payload range while preserving the suffix and final O, as observed
  /// in physical module reads at 19200 baud.
  ({int start, int end})? largeReadOmittedRange;

  /// Whether a module comes on line for 'TrMEYQ'. Without, it is only echoed.
  bool moduleAnswers = true;

  /// Drop [largeReadOmittedRange] only when the link is slower than this.
  int? largeReadOmittedBelow;

  /// Addresses that reject ordinary reads, to exercise failed fallback handling.
  final Set<int> failedReadAddresses = {};

  /// Offset applied to checksums to model corrupted data in transit.
  int checksumDelta = 0;
  String bankReadyStatus = 'OE';
  String bankPageStatus = 'OE';
  bool bankEndAcknowledged = true;
  bool bankContinuationEchoed = true;

  /// Commands received (fully assembled) for assertions in tests.
  final List<String> commandLog = [];

  /// Every command character received (excluding bulk upload data).
  final StringBuffer rawSent = StringBuffer();

  String _cmd = '';
  int _uploadRemaining = 0;
  int _uploadAddr = 0;
  bool _baudConfirmationPending = false;
  bool baudChangeConfirmed = true;

  /// Turn down the first confirmation of a new rate and announce the machine
  /// again, as a real one does when a probe too many came before it.
  bool baudAnnouncedAgain = false;
  bool _bankActive = false;

  static const _hex = '0123456789ABCDEF';

  @override
  bool get supportsBaudChange => true;

  @override
  bool get isRelay => false;

  @override
  bool get isOpen => _open;

  @override
  Stream<Uint8List> get incoming => _incoming.stream;

  @override
  Future<void> open() async => _open = true;

  @override
  Future<void> close() async {
    _open = false;
    await _incoming.close();
  }

  @override
  Future<void> setBaudRate(int baud) async => baudRate = baud;

  @override
  Future<void> send(Uint8List data) async {
    for (final b in data) {
      if (_uploadRemaining > 0) {
        memory[_uploadAddr++] = b;
        _uploadRemaining--;
        if (_uploadRemaining == 0) {
          _emit(_bankActive ? bankPageStatus : 'O');
        }
        continue;
      }
      if (_bankActive) {
        rawSent.writeCharCode(b);
        if (b == 0x59) {
          _emit(bankContinuationEchoed ? 'Y' : 'Q');
          _uploadRemaining = 256;
        } else {
          _bankActive = false;
          if (bankEndAcknowledged) _emit('N');
        }
        continue;
      }
      if (_baudConfirmationPending && baudAnnouncedAgain && b == 0x42) {
        baudAnnouncedAgain = false;
        _cmd = '';
        _emit('QBOS');
        continue;
      }
      _emitByte(b); // echo
      rawSent.writeCharCode(b);
      _cmd += String.fromCharCode(b);
      _process();
    }
  }

  void _process() {
    while (_cmd.isNotEmpty) {
      final complete = _isComplete(_cmd);
      final canExtend = _canExtend(_cmd);
      if (complete && !canExtend) {
        _respond(_cmd);
        _cmd = '';
        return;
      }
      if (canExtend) return; // still being typed
      // Invalid continuation: flush the longest complete prefix and resync.
      final split = _longestCompletePrefix(_cmd);
      if (split == null) {
        _cmd = _cmd.substring(1);
        continue;
      }
      _respond(_cmd.substring(0, split));
      _cmd = _cmd.substring(split);
    }
  }

  int? _longestCompletePrefix(String s) {
    for (var len = s.length - 1; len >= 1; len--) {
      if (_isComplete(s.substring(0, len))) return len;
    }
    return null;
  }

  bool _isComplete(String s) {
    if (s == 'RF?' || s == 'TrME' || s == 'TrMEYQ') return true;
    if (s.length == 7 && (s[0] == 'R' || s[0] == 'N') && _allHex(s, 1)) {
      return true;
    }
    if (s.length == 13 && s[0] == 'L' && _allHex(s, 1)) return true;
    if (s.length == 6 && s.startsWith('PS') && _allHex(s, 2)) return true;
    if (s.length == 4 && s.startsWith('PB') && _allHex(s, 2)) return true;
    if (s[0] == 'W' && s.endsWith('?') && s.length >= 8) {
      final body = s.substring(1, s.length - 1);
      return body.length >= 6 && body.length.isEven && _allHex(body, 0);
    }
    if (s.length == 1 && 'IVKGSXH'.contains(s)) return true;
    if (s == 'YQ') return true;
    if (s.length == 3 && s[0] == 'J' && _allHex(s, 1)) return true;
    if (s.length == 7 && s[0] == 'r' && _allHex(s, 1)) return true;
    if (s.length == 9 && (s[0] == 'w' || s[0] == 'Z') && _allHex(s, 1)) {
      return true;
    }
    return false;
  }

  bool _canExtend(String s) {
    for (final fixed in const ['RF?', 'TrMEYQ', 'TrME']) {
      if (fixed.startsWith(s) && fixed.length > s.length) return true;
    }
    if (s[0] == 'R' && s.length < 7 && _allHex(s, 1)) return true;
    if (s[0] == 'N' && s.length < 7 && _allHex(s, 1)) return true;
    if (s[0] == 'L' && s.length < 13 && _allHex(s, 1)) return true;
    if (s[0] == 'W' && !s.contains('?') && _allHex(s, 1)) return true;
    if ('PS'.startsWith(s)) return true;
    if ('PB'.startsWith(s)) return true;
    if (s.startsWith('PB') && s.length < 4 && _allHex(s, 2)) return true;
    if (s.startsWith('PS') && s.length < 6 && _allHex(s, 2)) return true;
    if (s[0] == 'r' && s.length < 7 && _allHex(s, 1)) return true;
    if ((s[0] == 'w' || s[0] == 'Z') && s.length < 9 && _allHex(s, 1)) {
      return true;
    }
    if (s[0] == 'J' && s.length < 3 && _allHex(s, 1)) return true;
    if (s == 'Y') return true; // waiting for the trailing 'Q'
    return false;
  }

  void _respond(String command) {
    commandLog.add(command);
    onCommand?.call(command);
    final refused = _resetPending && command.startsWith(RegExp('[RNWL]'));
    _resetPending = moduleNeedsReset && command == 'TrMEYQ';
    if (refused && command != 'RF?') {
      _emit('Q');
      return;
    }
    if (command == 'RF?' || command == 'TrME') return; // echo-only
    if (command == 'TrMEYQ') {
      if (moduleAnswers) _emit('O');
      return;
    }
    // Boot-loader command set (v2/v3): identity, version, ping, confirm and
    // execution control. The received letters are already echoed by send().
    if (command == 'V') {
      _emit(biosVersion.toRadixString(16).toUpperCase().padLeft(2, '0'));
      return;
    }
    if (command == 'K') {
      _emit('O');
      return;
    }
    if (command == 'I') {
      _emit('BERNINA Electronic AG\rBiosVersion: 1.20\rJuly 97\r');
      return;
    }
    if (command.startsWith('J') && command.length == 3) {
      _baudConfirmationPending = true;
      return;
    }
    if (command == 'YQ' && _baudConfirmationPending) {
      _baudConfirmationPending = false;
      if (baudChangeConfirmed) _emit('O');
      return;
    }
    if (command == 'YQ' ||
        command == 'G' ||
        command == 'S' ||
        command == 'X' ||
        command == 'H') {
      return; // echo-only
    }
    if (command.length == 7 && command[0] == 'r') {
      final addr = int.parse(command.substring(1), radix: 16);
      _emit('${_hexOf(_readBytes(addr, 1))}O');
      return;
    }
    if (command.length == 9 && (command[0] == 'w' || command[0] == 'Z')) {
      final addr = int.parse(command.substring(1, 7), radix: 16);
      memory[addr] = int.parse(command.substring(7, 9), radix: 16);
      _emit('O');
      return;
    }
    final type = command[0];
    if (type == 'R' && command.length == 7) {
      final addr = int.parse(command.substring(1), radix: 16);
      if (failedReadAddresses.contains(addr)) {
        _emit('Q');
        return;
      }
      final bytes = _readBytes(addr, 32);
      // 0xFFFED0 is the function-invocation status register: reads report 0x0002.
      if (addr == 0xFFFED0) {
        final status = (functionLog.isEmpty
                ? null
                : functionStatus?.call(functionLog.last)) ??
            0x0002;
        bytes[0] = (status >> 8) & 0xFF;
        bytes[1] = status & 0xFF;
      }
      _emit('${_hexOf(bytes)}O');
    } else if (type == 'N' && command.length == 7) {
      final addr = int.parse(command.substring(1), radix: 16);
      final bytes = _readBytes(addr, largeReadByteLimit ?? 256);
      final omitted = largeReadOmittedRange;
      if (omitted != null && baudRate < (largeReadOmittedBelow ?? baudRate + 1)) {
        bytes.removeRange(omitted.start, omitted.end);
      }
      _emitBytes(bytes);
      _emit('O');
    } else if (type == 'L') {
      final addr = int.parse(command.substring(1, 7), radix: 16);
      final len = int.parse(command.substring(7, 13), radix: 16);
      var sum = 0;
      for (var i = 0; i < len; i++) {
        sum += memory[addr + i] ?? 0;
      }
      _emit('${(sum + checksumDelta).toRadixString(16).toUpperCase().padLeft(8, '0')}O');
    } else if (type == 'W') {
      final addr = int.parse(command.substring(1, 7), radix: 16);
      final body = command.substring(7, command.length - 1);
      for (var i = 0; i < body.length; i += 2) {
        memory[addr + (i ~/ 2)] =
            int.parse(body.substring(i, i + 2), radix: 16);
      }
      if (addr == 0xFFFED0 && body.length >= 4) {
        functionLog.add(int.parse(body.substring(0, 4), radix: 16));
      }
    } else if (command.startsWith('PS')) {
      _uploadAddr = int.parse(command.substring(2), radix: 16) << 8;
      _uploadRemaining = 256;
      _emit('OE');
    } else if (command.startsWith('PB')) {
      _uploadAddr = int.parse(command.substring(2), radix: 16) << 16;
      _bankActive = true;
      _emit(bankReadyStatus);
    }
  }

  List<int> _readBytes(int addr, int count) =>
      List.generate(count, (i) => memory[addr + i] ?? 0);

  bool _allHex(String s, int from) {
    for (var i = from; i < s.length; i++) {
      if (!_hex.contains(s[i])) return false;
    }
    return true;
  }

  String _hexOf(List<int> bytes) {
    final sb = StringBuffer();
    for (final b in bytes) {
      sb.write(b.toRadixString(16).toUpperCase().padLeft(2, '0'));
    }
    return sb.toString();
  }

  void _emit(String s) =>
      _incoming.add(Uint8List.fromList(s.codeUnits.map((c) => c & 0xFF).toList()));

  void _emitBytes(List<int> bytes) =>
      _incoming.add(Uint8List.fromList(bytes.map((b) => b & 0xFF).toList()));

  /// Sends raw bytes to the computer, for protocols this class does not know.
  void emitBytes(List<int> bytes) => _emitBytes(bytes);

  void _emitByte(int b) => _incoming.add(Uint8List.fromList([b & 0xFF]));
}
