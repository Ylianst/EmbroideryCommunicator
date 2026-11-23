import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../../domain/models/enums.dart';
import '../command_result.dart';
import '../memory_block_transfer.dart';
import '../protocol_engine.dart';
import 'relay_connection.dart';

/// Timing for relay RPC calls.
class RelayTiming {
  final Duration requestTimeout;
  const RelayTiming({this.requestTimeout = const Duration(seconds: 10)});
  static const RelayTiming fast =
      RelayTiming(requestTimeout: Duration(seconds: 2));
}

/// [ProtocolEngine] that talks to an embroidery relay over its framed TCP /
/// WebSocket protocol (see `docs/TcpProtocol.md`).
///
/// Each request carries a request ID that the relay echoes, so responses are
/// correlated even if they arrive out of order. Block transfers are provided by
/// [MemoryBlockTransfer] on top of the single-command primitives.
class RelayEngine with MemoryBlockTransfer implements ProtocolEngine {
  RelayEngine(this.connection, {this.timing = const RelayTiming()});

  final RelayConnection connection;
  final RelayTiming timing;

  StreamSubscription<Uint8List>? _sub;
  final List<int> _buffer = [];
  final Map<String, _PendingRequest> _pending = {};
  int _nextId = 1;
  final _Mutex _mutex = _Mutex();
  bool supportsBaudChange = false;

  @override
  bool get isReady => connection.isConnected;

  /// Begins parsing frames. Call once after [RelayConnection.connect].
  void attach() => _sub ??= connection.incoming.listen(
        _onData,
        onDone: () => _failPending('Connection closed'),
        onError: (Object error) => _failPending('Connection error: $error'),
      );

  Future<void> detach() async {
    await _sub?.cancel();
    _sub = null;
    _buffer.clear();
    _failPending('Connection detached');
  }

  // ---------------------------------------------------------------------------
  // Primitives
  // ---------------------------------------------------------------------------

  @override
  Future<CommandResult> read(int address) => _mutex.run(() async {
        final f = await _request('READ', _ascii(_addr6(address)));
        if (f.type == 'RDAT') {
          final hex = _asciiOf(f.payload);
          return CommandResult.ok(response: hex, binaryData: _hexToBytes(hex));
        }
        return _failure(f);
      });

  @override
  Future<CommandResult> largeRead(int address) => _mutex.run(() async {
        final f = await _request('LRED', _ascii(_addr6(address)));
        if (f.type == 'LDAT') {
          return CommandResult.ok(
              binaryData: f.payload, response: _hexOf(f.payload));
        }
        return _failure(f);
      });

  // LRED is a raw N read in both relay implementations, without R fallback.
  @override
  Future<CommandResult> readFirmwarePage(int address) => largeRead(address);

  @override
  Future<CommandResult> write(int address, Uint8List data) => _mutex.run(() async {
        final payload = _ascii(_addr6(address) + _hexOf(data));
        final f = await _request('WRIT', payload);
        return _status(f, 'WACK', 'Wrote ${data.length} bytes');
      });

  @override
  Future<CommandResult> upload(int address, Uint8List data) => _mutex.run(() async {
        if (data.length != 256) {
          return CommandResult.failure('Data must be exactly 256 bytes');
        }
        final payload = <int>[..._ascii(_addr4(address)), ...data];
        final f = await _request('UPLD', payload);
        return _status(f, 'UACK', 'Uploaded 256 bytes');
      });

  @override
  Future<CommandResult> sum(int address, int length) => _mutex.run(() async {
        final payload = _ascii(_addr6(address) + _addr6(length));
        final f = await _request('CSUM', payload);
        if (f.type == 'RSUM') {
          return CommandResult.ok(response: _asciiOf(f.payload));
        }
        return _failure(f);
      });

  @override
  Future<CommandResult> protocolReset() => _mutex.run(() async {
        final f = await _request('RSET', const []);
        return _status(f, 'RACK', 'Protocol reset');
      });

  @override
  Future<CommandResult> sessionStart() => _mutex.run(() async {
        final f = await _request('SOPE', const []);
        return _status(f, 'SACK', 'Session opened');
      });

  @override
  Future<CommandResult> sessionEnd() => _mutex.run(() async {
    final f = await _request('SCLO', const []);
    return _status(f, 'SACK', 'Session closed');
  });

  Future<CommandResult> readBaudRate() => _mutex.run(_readBaudRateImpl);

  Future<CommandResult> _readBaudRateImpl() async {
    final f = await _request('GCFG', const []);
    if (f.type != 'RCFG') return _failure(f);
    try {
      final config = jsonDecode(utf8.decode(f.payload));
      if (config is! Map<String, dynamic> ||
          config['baudRate'] is! int ||
          ![4800, 19200, 57600, 115200].contains(config['baudRate'])) {
        return CommandResult.failure('Invalid relay baud rate response');
      }
      supportsBaudChange = config['baudChange'] == true;
      return CommandResult.ok(response: '${config['baudRate']}');
    } on FormatException catch (error) {
      return CommandResult.failure(
        'Invalid relay configuration response: $error',
      );
    }
  }

  Future<CommandResult> changeBaudRate(int baud) => _mutex.run(() async {
    if (![19200, 57600, 115200].contains(baud)) {
      return CommandResult.failure('Unsupported baud rate: $baud');
    }
    if (!supportsBaudChange) {
      return CommandResult.failure(
        'Update the relay/server to enable remote baud changes',
      );
    }
    final f = await _request('BAUD', _ascii('$baud'));
    final result = _status(f, 'BACK', 'Baud rate changed');
    if (!result.success) return result;
    final actual = await _readBaudRateImpl();
    if (!actual.success) return actual;
    if (actual.response != '$baud') {
      return CommandResult.failure(
        'Relay did not switch to $baud baud (reported ${actual.response})',
      );
    }
    return actual;
  });

  @override
  Future<CommandResult> checkFirmwareUpload({bool extendedBanks = false}) => _mutex.run(() async {
    final f = await _request('GCFG', const []);
    if (f.type != 'RCFG') return _failure(f);
    try {
      final config = jsonDecode(utf8.decode(f.payload));
      if (config is! Map<String, dynamic>) {
        return CommandResult.failure('Invalid relay configuration response');
      }
      if (config['firmwareUpload'] == true) {
        if (extendedBanks && config['firmwareSnapshotBanks'] != true) {
          return CommandResult.failure(
            'This relay does not support full candidate-bank snapshots. '
            'Update the relay/server and reconnect before uploading.',
          );
        }
        return CommandResult.ok();
      }
      return CommandResult.failure(
        'This relay does not support firmware upload. Update the relay/server and reconnect.',
      );
    } on FormatException catch (error) {
      return CommandResult.failure('Invalid relay configuration response: $error');
    }
  });

  @override
  Future<CommandResult> prepareFirmware(
    SessionMode target, {
    bool fastModuleSession = false,
    bool Function()? cancelled,
  }) => _mutex.run(() async {
    if (cancelled?.call() ?? false) {
      return CommandResult.failure('Firmware operation cancelled');
    }
    final f = await _request(
      'FWRD',
      _ascii(target == SessionMode.sewingMachine ? 'S' : 'E'),
    );
    final result = _status(f, 'FACK', 'Firmware target halted');
    if (!result.success) {
      return CommandResult.failure(
        '${result.errorMessage}. Firmware upload requires an updated relay/server.',
      );
    }
    return result;
  });

  @override
  Future<CommandResult> downloadBank(
    int bank,
    List<Uint8List> pages, {
    void Function(int done, int total)? progress,
    bool Function()? cancelled,
  }) => _mutex.run(() async {
    if (bank < 0 || bank > 255 ||
        pages.isEmpty || pages.length > 256 ||
        pages.any((page) => page.length != 256)) {
      return CommandResult.failure('A bank requires 1 to 256 complete pages and a valid bank number');
    }
    if (cancelled?.call() ?? false) {
      return CommandResult.failure('Firmware operation cancelled');
    }
    var acknowledged = -1;
    Future<CommandResult>? cancellation;
    final f = await _request(
      'PBAN',
      [
        ..._ascii(bank.toRadixString(16).toUpperCase().padLeft(2, '0')),
        for (final page in pages) ...page,
      ],
      progress: (frame) {
        final text = _asciiOf(frame.payload);
        if (!RegExp(r'^[0-9A-Fa-f]{4}$').hasMatch(text)) {
          throw const FormatException('Invalid firmware page progress');
        }
        final count = int.parse(text, radix: 16);
        if (count != acknowledged + 1 || count > pages.length) {
          throw const FormatException('Out-of-order firmware page progress');
        }
        acknowledged = count;
        progress?.call(count, pages.length);
        if (count < pages.length && cancellation == null &&
            (cancelled?.call() ?? false)) {
          cancellation = _request('BCAN', _ascii(frame.id)).then(
            (ack) => _status(ack, 'BCAK', 'Firmware cancellation requested'),
          );
        }
      },
    );
    final cancelAck = await cancellation;
    if (cancelAck != null && !cancelAck.success) return cancelAck;
    final result = _status(f, 'BPOK', 'Bank programmed');
    if (result.success && acknowledged != pages.length) {
      return CommandResult.failure('Relay acknowledged an incomplete firmware bank');
    }
    return result;
  });

  // ---------------------------------------------------------------------------
  // Framing
  // ---------------------------------------------------------------------------

  Future<_Frame> _request(
    String type,
    List<int> payload, {
    void Function(_Frame)? progress,
  }) {
    final id = (_nextId++ & 0xFFFFFFFF)
        .toRadixString(16)
        .toUpperCase()
        .padLeft(8, '0');
    final pending = _PendingRequest(progress);
    _pending[id] = pending;
    _armTimeout(id, pending);
    try {
      unawaited(connection.send(_buildFrame(type, id, payload)).then<void>(
        (_) {},
        onError: (Object error, StackTrace stack) {
          _complete(_errorFrame(id, 'Send failed: $error'));
        },
      ));
    } catch (error) {
      _complete(_errorFrame(id, 'Send failed: $error'));
    }
    return pending.completer.future;
  }

  void _armTimeout(String id, _PendingRequest pending) {
    if (_pending[id] != pending) return;
    pending.timer?.cancel();
    pending.timer = Timer(timing.requestTimeout, () {
      _complete(_errorFrame(id, 'timeout'));
    });
  }

  void _complete(_Frame frame) {
    final pending = _pending.remove(frame.id);
    if (pending == null) return;
    pending.timer?.cancel();
    pending.completer.complete(frame);
  }

  void _failPending(String message) {
    for (final id in _pending.keys.toList()) {
      _complete(_errorFrame(id, message));
    }
  }

  static _Frame _errorFrame(String id, String message) =>
      _Frame('ERRO', id, Uint8List.fromList(utf8.encode(jsonEncode({'error': message}))));

  static Uint8List _buildFrame(String type, String id, List<int> payload) {
    final header = type +
        id +
        payload.length.toRadixString(16).toUpperCase().padLeft(8, '0');
    return Uint8List.fromList([...header.codeUnits, ...payload]);
  }

  void _onData(Uint8List data) {
    _buffer.addAll(data);
    while (_buffer.length >= 20) {
      final header = String.fromCharCodes(_buffer.take(20));
      if (!RegExp(r'^[A-Z]{4}[0-9A-Fa-f]{16}$').hasMatch(header)) {
        _consumeUnframedError();
        return;
      }
      final type = header.substring(0, 4);
      final id = header.substring(4, 12);
      final lengthHex = header.substring(12, 20);
      if (!RegExp(r'^[0-9A-Fa-f]{8}$').hasMatch(id) ||
          !RegExp(r'^[0-9A-Fa-f]{8}$').hasMatch(lengthHex)) {
        _buffer.clear();
        _failPending('Invalid relay frame header');
        return;
      }
      final len = int.parse(lengthHex, radix: 16);
      if (len > 1048576) {
        _buffer.clear();
        _failPending('Relay frame exceeds maximum payload size');
        return;
      }
      if (_buffer.length < 20 + len) break;
      final payload = Uint8List.fromList(_buffer.sublist(20, 20 + len));
      _buffer.removeRange(0, 20 + len);
      final frame = _Frame(type, id, payload);
      final pending = _pending[id];
      if (type == 'BPRG' && pending?.progress != null) {
        try {
          pending!.progress!(frame);
          _armTimeout(id, pending);
        } catch (error) {
          _complete(_errorFrame(id, 'Firmware progress failed: $error'));
        }
      } else {
        _complete(frame);
      }
    }
  }

  /// The TCP relay reports serial-port startup failures as plain text before it
  /// has initialized the framed protocol. Preserve that diagnostic instead of
  /// discarding it as a malformed frame and letting the request time out.
  void _consumeUnframedError() {
    final newline = _buffer.indexOf(0x0A);
    if (newline < 0) return;

    var message = String.fromCharCodes(_buffer.sublist(0, newline)).trim();
    _buffer.removeRange(0, newline + 1);
    if (message.isEmpty) return;

    _failPending(message);
    _buffer.clear();
  }

  CommandResult _status(_Frame f, String okType, String message) {
    if (f.type == okType && f.payload.length == 1 && f.payload[0] == 0x4F) {
      return CommandResult.ok(response: message);
    }
    return _failure(f);
  }

  CommandResult _failure(_Frame f) {
    if (f.type == 'ERRO') {
      final response = _asciiOf(f.payload);
      try {
        final decoded = jsonDecode(response);
        if (decoded is Map<String, dynamic> && decoded['error'] is String) {
          return CommandResult.failure('Relay error: ${decoded['error']}');
        }
      } on FormatException {
        // Older relay servers may return a plain-text error payload.
      }
      return CommandResult.failure('Relay error: $response');
    }
    return CommandResult.failure('Unexpected relay response: ${f.type}');
  }

  static List<int> _ascii(String s) => s.codeUnits;
  static String _asciiOf(Uint8List b) => String.fromCharCodes(b);
  static String _addr6(int v) =>
      v.toRadixString(16).toUpperCase().padLeft(6, '0');
  static String _addr4(int v) =>
      (v >> 8).toRadixString(16).toUpperCase().padLeft(4, '0');

  static String _hexOf(Uint8List data) {
    final sb = StringBuffer();
    for (final b in data) {
      sb.write(b.toRadixString(16).toUpperCase().padLeft(2, '0'));
    }
    return sb.toString();
  }

  static Uint8List _hexToBytes(String hex) {
    if (hex.length % 2 != 0) return Uint8List(0);
    final bytes = Uint8List(hex.length ~/ 2);
    for (var i = 0; i < hex.length; i += 2) {
      final value = int.tryParse(hex.substring(i, i + 2), radix: 16);
      if (value == null) return Uint8List(0);
      bytes[i ~/ 2] = value;
    }
    return bytes;
  }
}

class _Frame {
  final String type;
  final String id;
  final Uint8List payload;
  const _Frame(this.type, this.id, this.payload);
}

class _PendingRequest {
  _PendingRequest(this.progress);
  final Completer<_Frame> completer = Completer<_Frame>();
  final void Function(_Frame)? progress;
  Timer? timer;
}

class _Mutex {
  Future<void> _tail = Future<void>.value();

  Future<T> run<T>(Future<T> Function() action) {
    final completer = Completer<void>();
    final previous = _tail;
    _tail = completer.future;
    return previous.then((_) => action()).whenComplete(completer.complete);
  }
}
