import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'relay_connection.dart';

/// Raw TCP relay connection (desktop platforms only).
class TcpRelayConnection implements RelayConnection {
  TcpRelayConnection(this.host, this.port);

  final String host;
  final int port;
  Socket? _socket;
  final StreamController<Uint8List> _incoming =
      StreamController<Uint8List>.broadcast();
  bool _connected = false;

  @override
  bool get isConnected => _connected;

  @override
  Stream<Uint8List> get incoming => _incoming.stream;

  @override
  Future<void> connect() async {
    final socket = await Socket.connect(host, port);
    _socket = socket;
    _connected = true;
    socket.listen(
      // Closing only ends our side: the relay may still send, or reset the
      // connection, after that.
      (data) {
        if (!_incoming.isClosed) _incoming.add(Uint8List.fromList(data));
      },
      onError: (Object error, StackTrace stack) {
        if (!_incoming.isClosed) _incoming.addError(error, stack);
      },
      onDone: () {
        _connected = false;
        if (!_incoming.isClosed) unawaited(_incoming.close());
      },
    );
  }

  @override
  Future<void> send(Uint8List data) async {
    final socket = _socket;
    if (socket == null) throw StateError('Relay not connected');
    socket.add(data);
    await socket.flush();
  }

  @override
  Future<void> close() async {
    _connected = false;
    await _socket?.close();
    if (!_incoming.isClosed) await _incoming.close();
  }
}

RelayConnection createTcpRelayConnection(String host, int port) =>
    TcpRelayConnection(host, port);
