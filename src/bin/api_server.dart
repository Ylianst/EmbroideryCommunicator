import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:embroidery_communicator/protocol/relay/relay_connection.dart';
import 'package:embroidery_communicator/protocol/relay/tcp_relay_connection.dart';
import 'package:embroidery_communicator/server/api_server.dart';
import 'package:embroidery_communicator/server/machine_connection.dart';
import 'package:embroidery_communicator/server/serial_port_selection.dart';
import 'package:embroidery_communicator/transport/desktop_serial_transport.dart';
import 'package:flutter_libserialport/flutter_libserialport.dart';

const _usage = '''
Usage: ./api-server [--serial PORT] [--listen HOST:PORT]
                    [--token-file PATH] [--relay tcp://HOST:PORT]
       ./api-server --list-ports
       ./api-server --build  (macOS/Linux: create a portable native bundle)

With one serial adapter, just run ./api-server. With several, use --serial.
Defaults: direct serial, automatic baud detection, http://127.0.0.1:8090.
Local requests need no token unless EMBROIDERY_API_TOKEN or --token-file is set.
A LAN listener automatically creates a saved token and prints it at startup.
--relay is optional; it replaces direct serial access (tcp, ws, or wss).
''';

String _generateToken() {
  final random = Random.secure();
  return base64Url.encode(List.generate(12, (_) => random.nextInt(256)));
}

File _defaultTokenFile() {
  final environment = Platform.environment;
  final home = environment['HOME'];
  final directory = switch (Platform.operatingSystem) {
    'windows' => environment['LOCALAPPDATA'] ?? environment['APPDATA'],
    'macos' => home == null ? null : '$home/Library/Application Support',
    _ =>
      environment['XDG_CONFIG_HOME'] ?? (home == null ? null : '$home/.config'),
  };
  if (directory == null || directory.isEmpty) {
    throw const FormatException(
      'No user config directory found. Set --token-file.',
    );
  }
  final sep = Platform.pathSeparator;
  return File('$directory${sep}EmbroideryCommunicator${sep}api-token');
}

Future<String> _loadOrCreateToken(File file) async {
  await file.parent.create(recursive: true);
  final handle = await file.open(mode: FileMode.append);
  try {
    await handle.lock(FileLock.blockingExclusive);
    if (!Platform.isWindows) {
      final result = await Process.run('chmod', ['600', file.absolute.path]);
      if (result.exitCode != 0) {
        throw FileSystemException(
          'Could not make the token file private.',
          file.path,
        );
      }
    }
    final length = await handle.length();
    await handle.setPosition(0);
    final stored = String.fromCharCodes(await handle.read(length)).trim();
    if (stored.isNotEmpty) return stored;

    final token = _generateToken();
    await handle.truncate(0);
    await handle.setPosition(0);
    await handle.writeString('$token\n');
    await handle.flush();
    return token;
  } finally {
    await handle.close();
  }
}

Future<void> main(List<String> args) async {
  if (args.contains('--help') || args.contains('-h')) {
    stdout.write(_usage);
    return;
  }
  if (args.length == 1 && args.single == '--generate-token') {
    stdout.writeln(_generateToken());
    return;
  }

  try {
    if (args.length == 1 && args.single == '--list-ports') {
      final ports = SerialPort.availablePorts;
      stdout.writeln(
        ports.isEmpty
            ? 'No serial ports found. Plug in the USB-to-serial adapter.'
            : ports.join('\n'),
      );
      return;
    }
    var listen = '127.0.0.1:8090';
    String? relay;
    String? serial;
    String? tokenFile;
    for (
      var i = args.isNotEmpty && args.first == '--run' ? 1 : 0;
      i < args.length;
      i += 2
    ) {
      if (i + 1 == args.length) {
        throw FormatException('Missing value for ${args[i]}.');
      }
      switch (args[i]) {
        case '--serial':
          serial = args[i + 1];
        case '--listen':
          listen = args[i + 1];
        case '--relay':
          relay = args[i + 1];
        case '--token-file':
          tokenFile = args[i + 1];
        default:
          throw FormatException('Unknown option: ${args[i]}.');
      }
    }

    final address = Uri.parse('http://$listen');
    final bind = address.host == 'localhost'
        ? InternetAddress.loopbackIPv4
        : InternetAddress.tryParse(address.host);
    if (bind == null ||
        !address.hasPort ||
        address.path.isNotEmpty ||
        address.hasQuery ||
        address.hasFragment ||
        address.userInfo.isNotEmpty) {
      throw const FormatException('Listen address must be an IP and port.');
    }
    if (serial != null && relay != null) {
      throw const FormatException('Choose either --serial or --relay.');
    }
    final endpoint = relay == null ? null : Uri.parse(relay);
    if (endpoint != null &&
        (endpoint.host.isEmpty ||
            endpoint.userInfo.isNotEmpty ||
            !const ['tcp', 'ws', 'wss'].contains(endpoint.scheme) ||
            (endpoint.scheme == 'tcp' &&
                (!endpoint.hasPort ||
                    endpoint.path.isNotEmpty ||
                    endpoint.hasQuery ||
                    endpoint.hasFragment)))) {
      throw const FormatException(
        'Relay must be a tcp://, ws:// or wss:// URL.',
      );
    }

    if (relay == null && serial == null) {
      final ports = SerialPort.availablePorts;
      final usbPorts = <String>{};
      for (final name in ports) {
        final port = SerialPort(name);
        try {
          if (port.transport == SerialPortTransport.usb) usbPorts.add(name);
        } finally {
          port.dispose();
        }
      }
      serial = selectSerialPort(
        ports,
        usbPorts: usbPorts,
        isMacOS: Platform.isMacOS,
      );
    }

    final override = Platform.environment['EMBROIDERY_API_TOKEN']?.trim();
    final String? token = override != null && override.isNotEmpty
        ? override
        : (tokenFile != null || !bind.isLoopback)
        ? await _loadOrCreateToken(
            tokenFile == null ? _defaultTokenFile() : File(tokenFile),
          )
        : null;
    if (token != null && !RegExp(r'^[!-~]+$').hasMatch(token)) {
      throw const FormatException(
        'The token must contain only printable ASCII without spaces.',
      );
    }
    final api = ApiServer(
      connectToMachine: endpoint == null
          ? () => SerialMachineConnection(
              (baud) => DesktopSerialTransport(
                serial!,
                baudRate: baud,
                pollInterval: const Duration(milliseconds: 2),
              ),
            )
          : () => RelayMachineConnection(
              endpoint.scheme == 'tcp'
                  ? createTcpRelayConnection(endpoint.host, endpoint.port)
                  : WebSocketRelayConnection(relay!),
            ),
      token: token,
      log: (message) =>
          stderr.writeln('[${DateTime.now().toIso8601String()}] $message'),
    );
    final server = await api.listen(bind, address.port);
    stdout.writeln(
      'Embroidery Communicator API: http://${bind.type == InternetAddressType.IPv6 ? '[${bind.address}]' : bind.address}:${server.port}',
    );
    stdout.writeln(
      relay == null
          ? 'Serial port: $serial (automatic baud detection)'
          : 'Relay: $relay',
    );
    if (token != null) stdout.writeln('Client token: $token');
    stdout.writeln(
      'Ready. GET /api/v1/status checks the server; GET /api/v1/machine checks the machine.',
    );
    stdout.writeln('Press Ctrl+C to stop.');
    var stopping = false;
    Future<void> stop(ProcessSignal _) async {
      if (stopping) return;
      stopping = true;
      stdout.writeln('Stopping after active requests finish…');
      await server.close();
      await api.whenIdle;
      exit(0);
    }

    ProcessSignal.sigint.watch().listen(stop);
    if (!Platform.isWindows) ProcessSignal.sigterm.watch().listen(stop);
  } on SerialPortError catch (error) {
    stderr.writeln('Serial access failed: $error');
    exitCode = 1;
  } on ArgumentError catch (error) {
    stderr.writeln('Could not start the API: $error');
    stderr.writeln(
      'If libserialport is missing, see docs/ApiServer.md or set LIBSERIALPORT_PATH to its full path.',
    );
    exitCode = 1;
  } on FormatException catch (error) {
    stderr.writeln(error.message);
    stderr.write(_usage);
    exitCode = 64;
  } on SocketException catch (error) {
    stderr.writeln(
      'Could not start the Embroidery Communicator API Server: $error',
    );
    exitCode = 1;
  } on FileSystemException catch (error) {
    stderr.writeln('Could not load or save the client token: $error');
    exitCode = 1;
  } on ProcessException catch (error) {
    stderr.writeln('Could not secure the client token file: ${error.message}');
    exitCode = 1;
  }
}
