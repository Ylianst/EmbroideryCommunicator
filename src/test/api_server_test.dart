import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:embroidery_communicator/protocol/machine_controller.dart';
import 'package:embroidery_communicator/protocol/relay/relay_connection.dart';
import 'package:embroidery_communicator/protocol/relay/relay_engine.dart';
import 'package:embroidery_communicator/protocol/relay/tcp_relay_connection.dart';
import 'package:embroidery_communicator/server/api_server.dart';
import 'package:embroidery_communicator/server/machine_connection.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_relay.dart';

const _exp = [1, 1, 10, 0, 0, 10];
const _designs = '/api/v1/designs';
const _flower = '$_designs?storage=card&name=Flower';

void main() {
  late HttpServer server;
  late HttpClient client;
  late _StorageRelay relay;

  Future<(int, Map<String, dynamic>)> request(
    String method,
    String path, {
    List<int>? exp,
    bool authenticate = true,
  }) async {
    final request = await client.openUrl(
      method,
      Uri.parse('http://127.0.0.1:${server.port}$path'),
    );
    if (authenticate) request.headers.set('Authorization', 'Bearer token');
    if (exp != null) {
      request.headers.contentType = ContentType.binary;
      request.add(exp);
    }
    final response = await request.close();
    final body = await utf8.decoder.bind(response).join();
    return (
      response.statusCode,
      body.isEmpty
          ? <String, dynamic>{}
          : jsonDecode(body) as Map<String, dynamic>,
    );
  }

  Future<Map<String, dynamic>> waitForJob(String path) async {
    for (var i = 0; i < 100; i++) {
      final (status, job) = await request('GET', path);
      expect(status, 200);
      if (job['state'] == 'saved' || job['state'] == 'failed') return job;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    fail('Upload did not finish.');
  }

  final logs = <String>[];
  var connections = 0;
  setUp(() async {
    logs.clear();
    connections = 0;
    relay = _StorageRelay();
    client = HttpClient();
    server = await ApiServer(
      connectToMachine: () {
        connections++;
        return RelayMachineConnection(relay, timing: RelayTiming.fast);
      },
      token: 'token',
      log: logs.add,
      controllerTiming: ControllerTiming.fast,
    ).listen(InternetAddress.loopbackIPv4, 0);
  });

  tearDown(() async {
    client.close(force: true);
    await server.close(force: true);
  });

  test('creates a named EXP and reports completed transfer', () async {
    final (status, accepted) = await request('POST', _flower, exp: _exp);
    expect(status, 202);
    final job = await waitForJob(accepted['statusUrl'] as String);
    expect(job['state'], 'saved');
    expect(job['bytesTransferred'], isPositive);
    expect(job['bytesTransferred'], job['bytesTotal']);
    expect(logs, contains('Upload 1: saved'));
    expect(relay.actions, ['save']);
    expect(relay.fileNames, ['Flower']);
    expect(relay.isConnected, isFalse);
    expect(
      List.generate(_exp.length + 2, (i) => relay.memory[0x028E98 + 176 + i]),
      [..._exp, 0x80, 0x81],
    );
  });

  test(
    'access logs report status without query strings or credentials',
    () async {
      final (status, _) = await request(
        'GET',
        '/api/v1/status?secret=private',
        authenticate: false,
      );
      expect(status, 401);
      await Future<void>.delayed(Duration.zero);
      expect(
        logs,
        contains(matches(r'^GET "/api/v1/status" HTTP 401 [0-9]+ ms$')),
      );
      expect(logs.join('\n'), isNot(contains('private')));
      expect(logs.join('\n'), isNot(contains('Bearer')));
    },
  );

  test('rejects a matching name without writing or deleting', () async {
    relay.seed('fLoWeR');
    final (status, body) = await request('POST', _flower, exp: _exp);
    expect(status, 409);
    expect(body['error'], 'name_exists');
    expect(relay.actions, isEmpty);
    expect(relay.fileNames, ['fLoWeR']);
  });

  test(
    'explicit overwrite lets the machine decide if a flagged design can be deleted',
    () async {
      relay.seed('Flower', attributes: 0xA4);
      final releaseDelete = relay.pauseDelete = Completer<void>();
      addTearDown(() {
        if (!releaseDelete.isCompleted) releaseDelete.complete();
      });
      final (status, accepted) = await request(
        'POST',
        '$_flower&overwrite=true',
        exp: _exp,
      );
      expect(status, 202);
      final path = accepted['statusUrl'] as String;
      await relay.deleting.future.timeout(const Duration(seconds: 2));
      final (_, active) = await request('GET', path);
      expect(active['state'], 'deleting');
      final (busy, conflict) = await request('GET', '$_designs?storage=card');
      expect(busy, 409);
      expect(conflict['error'], 'machine_busy');
      releaseDelete.complete();
      expect((await waitForJob(path))['state'], 'saved');
      expect(relay.actions, ['delete', 'save']);
      expect(relay.fileNames, ['Flower']);
      expect(connections, 1);
    },
  );

  test('a rejected delete stops overwrite before saving', () async {
    relay.seed('Flower', attributes: 0xA4);
    relay.failDelete = true;
    final (status, accepted) = await request(
      'POST',
      '$_flower&overwrite=true',
      exp: _exp,
    );
    expect(status, 202);
    final job = await waitForJob(accepted['statusUrl'] as String);
    expect(job['state'], 'failed');
    expect(job['error'], 'delete_failed');
    expect(relay.actions, ['delete']);
    expect(relay.fileNames, ['Flower']);
  });

  test(
    'a failed save after overwrite reports a failed job without restoring',
    () async {
      relay.seed('Flower');
      relay.failSave = true;
      final (status, accepted) = await request(
        'POST',
        '$_flower&overwrite=true',
        exp: _exp,
      );
      expect(status, 202);
      final job = await waitForJob(accepted['statusUrl'] as String);
      expect(job['state'], 'failed');
      expect(job['error'], 'outcome_unknown');
      expect(relay.actions, ['delete', 'save']);
      expect(relay.fileNames, isEmpty);
    },
  );

  test(
    'rejects unauthorized and malformed uploads before opening the relay',
    () async {
      final (unauthorized, _) = await request(
        'POST',
        _flower,
        exp: _exp,
        authenticate: false,
      );
      final (badExp, _) = await request('POST', _flower, exp: [0]);
      final (badOverwrite, _) = await request(
        'POST',
        '$_flower&overwrite=yes',
        exp: _exp,
      );
      expect((unauthorized, badExp, badOverwrite), (401, 400, 400));
      expect(connections, 0);
    },
  );

  test('lists designs and deletes the name requested', () async {
    relay.seed('Flower');
    final (status, body) = await request('GET', '$_designs?storage=card');
    expect(status, 200);
    expect(body['designs'], [
      {'name': 'Flower', 'readOnly': false},
    ]);

    // The fake connection streams are single-session, like the real clients.
    relay = _StorageRelay()..seed('Flower', attributes: 0xA4);
    expect(
      (await request('DELETE', '/api/v1/design?storage=card&name=Flower')).$1,
      204,
    );
    expect(relay.actions, ['delete']);
  });

  test('serves the stored EXP and machine preview as binary data', () async {
    Future<List<int>> getBytes(String path) async {
      final request = await client.getUrl(
        Uri.parse(
          'http://127.0.0.1:${server.port}$path?storage=card&name=Flower',
        ),
      );
      request.headers.set('Authorization', 'Bearer token');
      final response = await request.close();
      expect(response.statusCode, 200);
      expect(
        response.headers.contentType?.mimeType,
        'application/octet-stream',
      );
      return response.expand((chunk) => chunk).toList();
    }

    relay.seed('Flower');
    relay.memory[0x028F43] = _exp.length + 2;
    final storedExp = [..._exp, 0x80, 0x81];
    for (var i = 0; i < storedExp.length; i++) {
      relay.memory[0x028F48 + i] = storedExp[i];
    }
    expect(await getBytes('/api/v1/design'), _exp);

    relay = _StorageRelay()..seed('Flower');
    relay.memory[0x02452E] = 0x80;
    final preview = await getBytes('/api/v1/preview');
    expect(preview, [0x80, ...List.filled(557, 0)]);
  });

  test('a TCP relay may still send after it was closed here', () async {
    final tcp = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(tcp.close);
    final sent = Completer<void>();
    tcp.listen((socket) {
      socket.listen(
        (_) {},
        onDone: () async {
          socket.write('too late');
          await socket.close();
          sent.complete();
        },
      );
    });
    final connection = createTcpRelayConnection('127.0.0.1', tcp.port);
    await connection.connect();
    await connection.close();
    await sent.future;
    // An error in the listener would fail the test here.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(connection.isConnected, isFalse);
  });

  test('reports TCP and WebSocket busy responses', () async {
    await server.close(force: true);
    final tcp = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final ws = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(tcp.close);
    addTearDown(() => ws.close(force: true));
    tcp.listen((socket) async {
      socket.write('Server busy - only one connection allowed\n');
      await socket.close();
      socket.destroy();
    });
    ws.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      // dart:io cannot send 1013, so exercise the busy close reason here.
      await socket.close(1011, 'Server busy - only one connection allowed');
    });

    for (final connect in <MachineConnection Function()>[
      () => RelayMachineConnection(
        createTcpRelayConnection('127.0.0.1', tcp.port),
        timing: RelayTiming.fast,
      ),
      () => RelayMachineConnection(
        WebSocketRelayConnection('ws://127.0.0.1:${ws.port}/ws'),
        timing: RelayTiming.fast,
      ),
    ]) {
      server = await ApiServer(
        connectToMachine: connect,
        token: 'token',
      ).listen(InternetAddress.loopbackIPv4, 0);
      final (status, body) = await request('GET', '$_designs?storage=card');
      expect(status, 409);
      expect(body['error'], 'machine_busy');
      await server.close(force: true);
    }
  });
}

class _StorageRelay extends FakeRelay {
  _StorageRelay() {
    memory[0xFFFED9] = 1; // PC card inserted.
  }

  final actions = <String>[];
  final deleting = Completer<void>();
  Completer<void>? pauseDelete;
  bool failDelete = false;
  bool failSave = false;

  List<String> get fileNames {
    if (memory[0x024080] != 1) return [];
    return [
      String.fromCharCodes(
        List.generate(
          32,
          (i) => memory[0x0240D5 + i] ?? 0,
        ).takeWhile((byte) => byte != 0),
      ),
    ];
  }

  void seed(String name, {int attributes = 0x84}) {
    memory[0x024080] = 1;
    memory[0x0240B9] = attributes;
    for (var i = 0; i < name.length; i++) {
      memory[0x0240D5 + i] = name.codeUnitAt(i);
    }
  }

  @override
  Future<void> send(Uint8List data) async {
    if (data.length >= 30 && String.fromCharCodes(data.take(4)) == 'WRIT') {
      final command = String.fromCharCodes(data.skip(20));
      if (command == 'FFFED00801') {
        actions.add('delete');
        deleting.complete();
        if (failDelete) {
          throw const SocketException('Machine rejected the delete');
        }
        await pauseDelete?.future;
        memory[0x024080] = 0;
      } else if (command == 'FFFED00201') {
        actions.add('save');
        if (failSave) {
          throw const SocketException('Connection lost during save');
        }
        memory[0x024080] = 1;
        memory[0x0240B9] = 0xA4 & ~0x20;
      }
    }
    await super.send(data);
  }
}
