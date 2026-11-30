import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import '../transport.dart';
import 'web_serial_interop.dart';

/// [Transport] backed by the Web Serial API for the web target.
///
/// Web Serial requires closing and reopening the port to change baud rate.
/// The incoming stream remains attached across that transition.
class WebSerialTransport implements Transport {
  WebSerialTransport(this._port, {this.baudRate = 19200});

  final WebSerialPort _port;
  int baudRate;

  final StreamController<Uint8List> _incoming =
      StreamController<Uint8List>.broadcast();
  ReadableStreamReader? _reader;
  WritableStreamWriter? _writer;
  bool _open = false;
  bool _reading = false;
  Future<void>? _readTask;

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
    await _port
        .open(SerialOptions(
          baudRate: baudRate,
          dataBits: 8,
          stopBits: 1,
          parity: 'none',
          flowControl: 'none',
        ))
        .toDart;
    _open = true;
    _writer = _port.writable?.getWriter();
    _reader = _port.readable?.getReader();
    _readTask = _readLoop();
  }

  Future<void> _readLoop() async {
    final reader = _reader;
    if (reader == null) return;
    _reading = true;
    try {
      while (_reading) {
        final result = await reader.read().toDart;
        if (result.done) break;
        final value = result.value;
        if (value != null) _incoming.add(value.toDart);
      }
    } catch (e) {
      if (!_incoming.isClosed) _incoming.addError(e);
    }
  }

  @override
  Future<void> send(Uint8List data) async {
    final writer = _writer;
    if (!_open || writer == null) {
      throw StateError('Serial port is not open');
    }
    await writer.write(data.toJS).toDart;
  }

  @override
  Future<void> setBaudRate(int baud) async {
    if (!_open) throw StateError('Serial port is not open');
    if (baud == baudRate) return;
    await _closePort();
    baudRate = baud;
    await open();
  }

  Future<void> _closePort() async {
    _reading = false;
    _open = false;
    await _reader?.cancel().toDart;
    await _readTask;
    _reader?.releaseLock();
    await _writer?.close().toDart;
    _writer?.releaseLock();
    await _port.close().toDart;
    _reader = null;
    _writer = null;
    _readTask = null;
  }

  @override
  Future<void> close() async {
    try {
      if (_reader != null || _writer != null || _open) await _closePort();
    } finally {
      if (!_incoming.isClosed) await _incoming.close();
    }
  }
}

/// Factory used by the conditional import in `serial_transport.dart` on web.
Transport createSerialTransport(String portName, {int baudRate = 19200}) {
  final port = webPortRegistry[portName];
  if (port == null) {
    throw StateError('Unknown web serial port: $portName');
  }
  return WebSerialTransport(port, baudRate: baudRate);
}
