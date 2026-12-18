import 'dart:async';
import 'dart:typed_data';

import 'package:embroidery_communicator/transport/transport.dart';

/// The sewing machine's boot ROM, as far as a burn needs it: the window at
/// reset, the rate change, reads and writes of single bytes, the flash's own
/// identification, 'PB' and 'L'.
///
/// Like the real one it takes one character at a time. Two in one go, other
/// than the raw bytes of a page, are counted in [overruns].
class FakeBootRom implements Transport {
  static const int _first = 0x200000;

  final Uint8List _flash = Uint8List(0x200000)..fillRange(0, 0x200000, 0xFF);
  StreamController<Uint8List> _incoming =
      StreamController<Uint8List>.broadcast();

  /// Maker and device, or null for a bank that answers nothing.
  (int, int)? flash = (0x1F, 0xD5);

  /// Whether this is the sewing machine's processor rather than the module's.
  bool sewing = true;

  /// The machine claims to change rate and then does not turn up at it.
  bool refuseRate = false;

  /// The claim comes too late and the application starts.
  bool handsOver = false;

  /// A page whose status is 'V', a byte that quietly does not program, and a
  /// page from which on nothing is answered any more.
  int? badPage, dropAt, silentFrom;
  void Function(int address)? onPage;

  /// Holds up the answer to every page, if set, until it completes.
  Future<void>? hold;

  final List<String> log = [];
  int overruns = 0;
  int baudRate = 19200;

  bool _open = true;
  bool _autoselect = false;
  int _unlock = 0;
  String _claim = '';
  bool _booting = false;
  String? _command;
  int? _page;
  List<int>? _raw;

  Uint8List get application => Uint8List.fromList(_flash);

  void erase() => _flash.fillRange(0, _flash.length, 0xFF);

  void install(String version) {
    erase();
    _flash.setAll(0x100, [...version.codeUnits, 0, ...'English'.codeUnits, 0]);
  }

  /// Switched off and on: whatever was going on is forgotten.
  void powerCycle() {
    baudRate = 19200;
    _command = null;
    _page = null;
    _raw = null;
    _autoselect = false;
    scheduleMicrotask(() => _announce(booting: true));
  }

  void _announce({required bool booting}) {
    _claim = 'EB';
    _booting = booting;
    // A glitch on the line first, as there is when a machine is switched on.
    _emit('\x00BOS');
  }

  void _emit(String text) {
    if (_open) _incoming.add(Uint8List.fromList(text.codeUnits));
  }

  @override
  Future<void> send(Uint8List data) async {
    if (!_open) throw StateError('Serial port is not open');
    if (data.length > 1 && _raw == null) overruns++;
    data.forEach(_byte);
  }

  void _byte(int byte) {
    final ch = String.fromCharCode(byte);
    if (_raw case final raw?) {
      raw.add(byte);
      if (raw.length == 256) _program(raw);
      return;
    }
    if (_claim.isNotEmpty) {
      if (ch != _claim[0]) {
        _claim = 'EB';
        _emit('Q');
        return;
      }
      _emit(ch);
      _claim = _claim.substring(1);
      if (_claim.isEmpty && _booting) _emit(handsOver ? 'N' : 'M');
      return;
    }
    if (_page case final page?) {
      if (ch == 'Y') {
        if (page >= (silentFrom ?? 0x400000)) return;
        // Parts other than the A4 have a sector erased before the echo.
        if (page & 0xFFFF == 0 && flash?.$2 != 0xA4) {
          _flash.fillRange(page - _first, page - _first + 0x10000, 0xFF);
        }
        _raw = [];
        _emit('Y');
      } else {
        _page = null;
        _emit('N');
      }
      return;
    }
    if (ch == '?') {
      _command = null;
      _emit(ch);
      return;
    }
    _emit(ch);
    final command = _command = (_command ?? '') + ch;
    final complete = switch (command[0]) {
      'H' || 'X' || 'F' => true,
      'J' => command.length == 3,
      'P' => command.length == 4,
      'R' => command.length == 7 || command == 'RF',
      'r' => command.length == 7,
      'w' => command.length == 9,
      'L' => command.length == 13,
      _ => throw StateError('Unexpected command "$command"'),
    };
    if (!complete || command == 'RF') return;
    _command = null;
    _run(command);
  }

  void _run(String command) {
    int hex(int from, int to) =>
        int.parse(command.substring(from, to), radix: 16);
    if (!'Rrw'.contains(command[0])) log.add(command);
    switch (command[0]) {
      case 'J':
        if (refuseRate) {
          Timer(const Duration(seconds: 6), () => _announce(booting: false));
        } else {
          Timer.run(() => _announce(booting: false));
        }
      case 'R':
        final address = hex(1, 7);
        final bytes = [for (var i = 0; i < 32; i++) _peek(address + i)];
        _emit('${bytes.map(_two).join()}O');
      case 'r':
        _emit('${_two(_peek(hex(1, 7)))}O');
      case 'w':
        _emit(_write(hex(1, 7), hex(7, 9)) ? 'O' : 'N');
      case 'P':
        const takes = {(0x1F, 0xA4), (0x1F, 0xD5), (0x01, 0xAD)};
        if (takes.contains(flash)) {
          _page = hex(2, 4) << 16;
          _emit('OE');
        } else {
          _emit('V');
        }
      case 'L':
        final from = hex(1, 7) - _first;
        final sum = _flash
            .sublist(from, from + hex(7, 13))
            .fold(0, (sum, byte) => sum + byte);
        _emit('${sum.toRadixString(16).toUpperCase().padLeft(8, '0')}O');
    }
  }

  static String _two(int value) =>
      value.toRadixString(16).toUpperCase().padLeft(2, '0');

  int _peek(int address) {
    if (address == 0x57FF80) return sewing ? 0xB4 : 0x00;
    if (address < _first || address >= 0x400000) return 0;
    if (_autoselect && address & 0xFFFF < 2) {
      return address.isEven ? flash!.$1 : flash!.$2;
    }
    return _flash[address - _first];
  }

  /// A flash stores nothing that is simply written to it.
  bool _write(int address, int value) {
    final offset = address & 0xFFFF;
    if (_unlock == 0 && offset == 0x5555 && value == 0xAA) {
      _unlock = 1;
    } else if (_unlock == 1 && offset == 0x2AAA && value == 0x55) {
      _unlock = 2;
    } else {
      if (_unlock == 2 && offset == 0x5555 && flash != null) {
        _autoselect = value == 0x90;
      }
      _unlock = 0;
    }
    return false;
  }

  void _program(List<int> page) {
    final address = _page!;
    for (var i = 0; i < 256; i++) {
      if (address + i != dropAt) _flash[address + i - _first] = page[i];
    }
    _raw = null;
    _page = address + 256;
    onPage?.call(address);
    final status = address == badPage ? 'VE' : 'OE';
    if (hold case final hold?) {
      unawaited(hold.then((_) => _emit(status)));
    } else {
      _emit(status);
    }
  }

  @override
  bool get supportsBaudChange => true;
  @override
  bool get isRelay => false;
  @override
  bool get isOpen => _open;
  @override
  Stream<Uint8List> get incoming => _incoming.stream;

  @override
  Future<void> open() async {
    if (_incoming.isClosed) {
      _incoming = StreamController<Uint8List>.broadcast();
    }
    _open = true;
  }

  @override
  Future<void> setBaudRate(int baud) async => baudRate = baud;

  @override
  Future<void> close() async {
    _open = false;
    if (!_incoming.isClosed) await _incoming.close();
  }
}
