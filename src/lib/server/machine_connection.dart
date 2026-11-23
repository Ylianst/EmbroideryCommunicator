import '../protocol/protocol_engine.dart';
import '../protocol/protocol_timing.dart';
import '../protocol/relay/relay_connection.dart';
import '../protocol/relay/relay_engine.dart';
import '../protocol/serial_protocol_engine.dart';
import '../transport/transport.dart';

/// One operation's connection. Always closed, including after failed opens.
abstract interface class MachineConnection {
  Future<ProtocolEngine> open();
  Future<void> close();
}

class MachineConnectionException implements Exception {
  const MachineConnectionException(
    this.code,
    this.message, {
    this.status = 502,
  });
  final String code;
  final String message;
  final int status;
  @override
  String toString() => message;
}

/// Detects and keeps the current serial baud, matching desktop Auto mode.
class SerialMachineConnection implements MachineConnection {
  SerialMachineConnection(
    this.createTransport, {
    this.timing = const ProtocolTiming(),
    this.baudRates = const [19200, 57600, 115200, 4800],
  });

  final Transport Function(int baudRate) createTransport;
  final ProtocolTiming timing;
  final List<int> baudRates;
  Transport? _transport;
  SerialProtocolEngine? _engine;

  @override
  Future<ProtocolEngine> open() async {
    for (final baud in baudRates) {
      final transport = _transport = createTransport(baud);
      try {
        await transport.open();
      } catch (error) {
        await close();
        throw MachineConnectionException(
          'serial_unavailable',
          'Could not open the serial port. Disconnect the desktop app and check the adapter and port permissions. $error',
        );
      }
      try {
        final engine = _engine = SerialProtocolEngine(
          transport,
          timing: timing,
        );
        engine.attach();
        if ((await engine.protocolReset()).success) {
          return engine;
        }
      } catch (_) {
        await close();
        rethrow;
      }
      await close();
    }
    throw const MachineConnectionException(
      'machine_unavailable',
      'No machine responded. Check that the machine is on and the serial cable is connected.',
    );
  }

  @override
  Future<void> close() async {
    final engine = _engine;
    final transport = _transport;
    _engine = null;
    _transport = null;
    try {
      await engine?.detach();
    } finally {
      await transport?.close();
    }
  }
}

class RelayMachineConnection implements MachineConnection {
  RelayMachineConnection(this.connection, {this.timing = const RelayTiming()});
  final RelayConnection connection;
  final RelayTiming timing;
  RelayEngine? _engine;

  @override
  Future<ProtocolEngine> open() async {
    final engine = _engine = RelayEngine(connection, timing: timing);
    engine.attach();
    try {
      await connection.connect();
    } catch (error) {
      throw MachineConnectionException(
        'relay_unavailable',
        'Could not connect to the relay: $error',
      );
    }
    final result = await engine.protocolReset();
    if (!result.success) {
      final detail = result.errorMessage ?? 'The machine did not respond.';
      if (detail.toLowerCase().contains('server busy') ||
          connection is WebSocketRelayConnection &&
              (connection as WebSocketRelayConnection).rejectedAsBusy) {
        throw const MachineConnectionException(
          'machine_busy',
          'The machine is already in use.',
          status: 409,
        );
      }
      throw MachineConnectionException('relay_unavailable', detail);
    }
    return engine;
  }

  @override
  Future<void> close() async {
    try {
      await _engine?.detach();
    } finally {
      await connection.close();
    }
  }
}
