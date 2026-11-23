import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:embroidery_communicator/protocol/machine_controller.dart';
import 'package:embroidery_communicator/protocol/protocol_timing.dart';
import 'package:embroidery_communicator/server/api_server.dart';
import 'package:embroidery_communicator/server/machine_connection.dart';
import 'package:embroidery_communicator/server/serial_port_selection.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_machine.dart';

void main() {
  test('auto-selects USB without mistaking virtual ports for adapters', () {
    expect(
      selectSerialPort(
        ['/dev/cu.Bose', '/dev/tty.usb', '/dev/cu.usb'],
        usbPorts: {'/dev/tty.usb', '/dev/cu.usb'},
        isMacOS: true,
      ),
      '/dev/cu.usb',
    );
    expect(selectSerialPort(['COM1', 'COM3'], usbPorts: {'COM3'}), 'COM3');
    expect(
      () => selectSerialPort(['COM3', 'COM4'], usbPorts: {'COM3', 'COM4'}),
      throwsFormatException,
    );
    expect(() => selectSerialPort([]), throwsFormatException);
    expect(selectSerialPort(['/dev/ttyS0']), '/dev/ttyS0');
    expect(
      selectSerialPort([
        '/dev/cu.BoseAE2SoundLink',
        '/dev/cu.usbserial-FTYO5KCM',
      ], isMacOS: true),
      '/dev/cu.usbserial-FTYO5KCM',
    );
  });

  for (final baud in [19200, 57600, 115200, 4800]) {
    test(
      'native API Auto keeps detected $baud baud without switching',
      () async {
        final machine = FakeMachine()..baudRate = baud;
        final connection = SerialMachineConnection(
          (_) => machine,
          timing: ProtocolTiming.fast,
          baudRates: [baud],
        );
        addTearDown(connection.close);

        final engine = await connection.open();

        expect(machine.baudRate, baud);
        expect(
          machine.commandLog.where((command) => command.startsWith('J')),
          isEmpty,
        );
        expect((await engine.read(0x200100)).success, isTrue);
      },
    );
  }

  test('serial baud detection releases unsuccessful transports', () async {
    final attempts = <FakeMachine>[];
    final connection = SerialMachineConnection(
      (baud) {
        final fake = baud == 19200 ? _SilentMachine() : FakeMachine();
        attempts.add(fake);
        return fake;
      },
      timing: ProtocolTiming.fast,
      baudRates: [19200, 57600],
    );
    await connection.open();
    expect(attempts, hasLength(2));
    expect(attempts.first.isOpen, false);
    expect(attempts.last.isOpen, true);
    await connection.close();
    expect(attempts.last.isOpen, false);
  });

  test('tokenless local HTTP lists and uploads over direct serial', () async {
    final machines = <FakeMachine>[];
    final api = ApiServer(
      connectToMachine: () => SerialMachineConnection(
        (baud) {
          final machine = FakeMachine();
          machines.add(machine);
          machine.memory[0x57FF80] = 0x80;
          machine.memory[0x57FF81] = 0x00;
          return machine;
        },
        timing: ProtocolTiming.fast,
        baudRates: [19200],
      ),
      controllerTiming: ControllerTiming.fast,
    );
    final server = await api.listen(InternetAddress.loopbackIPv4, 0);
    final client = HttpClient();
    addTearDown(() async {
      client.close(force: true);
      await server.close(force: true);
      await api.whenIdle;
    });
    Future<(int, Map<String, dynamic>)> request(
      String path, {
      List<int>? data,
      String? origin,
      String? host,
    }) async {
      final req = await client.openUrl(
        data == null ? 'GET' : 'POST',
        Uri.parse('http://127.0.0.1:${server.port}$path'),
      );
      if (origin != null) req.headers.set('Origin', origin);
      if (host != null) req.headers.set('Host', host);
      if (data != null) {
        req.headers.contentType = ContentType.binary;
        req.add(data);
      }
      final response = await req.close();
      return (
        response.statusCode,
        jsonDecode(await utf8.decoder.bind(response).join())
            as Map<String, dynamic>,
      );
    }

    expect((await request('/api/v1/status')).$1, 200);
    expect(machines, isEmpty);
    expect(
      (await request('/api/v1/status', origin: 'https://other.example')).$1,
      403,
    );
    expect((await request('/api/v1/status', host: 'other.example')).$1, 403);
    expect(machines, isEmpty);
    final (listed, directory) = await request('/api/v1/designs?storage=module');
    expect(listed, 200);
    expect(directory['designs'], isEmpty);
    expect(machines.single.isOpen, false);

    final (accepted, upload) = await request(
      '/api/v1/designs?storage=module&name=Flower',
      data: [1, 1, 10, 0, 0, 10],
    );
    expect(accepted, 202);
    await api.whenIdle;
    final (_, job) = await request(upload['statusUrl'] as String);
    expect(job['state'], 'saved');
    expect(job['bytesTransferred'], job['bytesTotal']);
    expect(machines.last.isOpen, false);
    expect(machines.last.memory[0x0240D5], 'F'.codeUnitAt(0));
  });

  test(
    'duplicate Origin headers are rejected and the server stays available',
    () async {
      var connections = 0;
      final api = ApiServer(
        connectToMachine: () {
          connections++;
          throw StateError('Origin rejection must not access the machine');
        },
      );
      final server = await api.listen(InternetAddress.loopbackIPv4, 0);
      final client = HttpClient();
      addTearDown(() async {
        client.close(force: true);
        await server.close(force: true);
      });
      final url = Uri.parse('http://127.0.0.1:${server.port}/api/v1/status');
      final origin = 'http://127.0.0.1:${server.port}';
      final invalid = await client.getUrl(url);
      invalid.headers.add('Origin', origin);
      invalid.headers.add('Origin', origin);
      final rejected = await invalid.close();
      expect(rejected.statusCode, 403);
      final body = jsonDecode(await utf8.decoder.bind(rejected).join());
      expect(body['error'], 'forbidden_origin');
      expect(connections, 0);

      final valid = await client.getUrl(url);
      valid.headers.set('Origin', origin);
      final accepted = await valid.close();
      expect(accepted.statusCode, 200);
      await accepted.drain<void>();
      expect(connections, 0);
    },
  );

  test('serial open failures are actionable and release resources', () async {
    final machine = _CannotOpenMachine();
    final connection = SerialMachineConnection((_) => machine);
    await expectLater(
      connection.open(),
      throwsA(
        isA<MachineConnectionException>().having(
          (e) => e.code,
          'code',
          'serial_unavailable',
        ),
      ),
    );
    expect(machine.closed, true);
  });
}

class _SilentMachine extends FakeMachine {
  @override
  Future<void> send(Uint8List data) async {}
}

class _CannotOpenMachine extends FakeMachine {
  bool closed = false;
  @override
  Future<void> open() async => throw const FileSystemException('Port in use');
  @override
  Future<void> close() async {
    closed = true;
    await super.close();
  }
}
