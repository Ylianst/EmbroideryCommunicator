import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:embroidery_communicator/domain/models/embroidery_file.dart';
import 'package:embroidery_communicator/domain/models/enums.dart';
import 'package:embroidery_communicator/protocol/machine_controller.dart';
import 'package:embroidery_communicator/protocol/protocol_timing.dart';
import 'package:embroidery_communicator/server/machine_connection.dart';
import 'package:embroidery_communicator/state/api_server_io.dart';
import 'package:embroidery_communicator/state/preferences.dart';
import 'package:embroidery_communicator/state/session.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_machine.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ProviderContainer container;
  late SharedPreferences prefs;
  late _PausableMachine machine;
  late HttpClient client;
  late Uri address;
  late int transportCreations;

  MachineSessionNotifier session() =>
      container.read(machineSessionProvider.notifier);

  Future<(int, List<int>)> request(
    String method,
    String path, {
    List<int>? exp,
  }) async {
    final request = await client.openUrl(method, address.resolve(path));
    if (exp != null) {
      request.headers.contentType = ContentType.binary;
      request.add(exp);
    }
    final response = await request.close();
    return (
      response.statusCode,
      await response.expand((chunk) => chunk).toList(),
    );
  }

  Future<void> start() async {
    await container.read(apiServerEnabledProvider.notifier).select(true);
    address = (await container.read(embeddedApiServerProvider.future))!;
  }

  void seedDesign() {
    machine.memory[0x024080] = 1;
    machine.memory[0x0240B9] = 0x84;
    for (var i = 0; i < 'Flower'.length; i++) {
      machine.memory[0x0240D5 + i] = 'Flower'.codeUnitAt(i);
    }
    machine.memory[0x02452E] = 0x80;
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    machine = _PausableMachine();
    transportCreations = 0;
    machine.memory[0x57FF80] = 0xB4;
    machine.memory[0x57FF81] = 0xA5;
    container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiServerPortProvider.overrideWithValue(0),
        transportFactoryProvider.overrideWithValue((
          port, {
          int baudRate = 19200,
        }) {
          transportCreations++;
          return machine;
        }),
        protocolTimingProvider.overrideWithValue(ProtocolTiming.fast),
        controllerTimingProvider.overrideWithValue(ControllerTiming.fast),
      ],
    );
    client = HttpOverrides.runWithHttpOverrides(
      HttpClient.new,
      _RealHttpOverrides(),
    );
  });

  tearDown(() async {
    client.close(force: true);
    await session().disconnect();
    container.dispose();
  });

  test('toggle persists, starts a responsive listener, and stops it', () async {
    expect(await container.read(embeddedApiServerProvider.future), isNull);
    await start();
    expect(prefs.getBool('api_server_enabled'), isTrue);
    expect((await request('GET', '/api/v1/status')).$1, 200);

    await container.read(apiServerEnabledProvider.notifier).select(false);
    expect(await container.read(embeddedApiServerProvider.future), isNull);
    expect(prefs.getBool('api_server_enabled'), isFalse);
    await expectLater(
      request('GET', '/api/v1/status'),
      throwsA(isA<IOException>()),
    );

    await start();
    final restored = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiServerPortProvider.overrideWithValue(0),
      ],
    );
    addTearDown(restored.dispose);
    final restoredAddress = (await restored.read(
      embeddedApiServerProvider.future,
    ))!;
    final response = await (await client.getUrl(
      restoredAddress.resolve('/api/v1/status'),
    )).close();
    expect(response.statusCode, 200);
    await response.drain<void>();
  });

  test('reports bind failures instead of claiming to run', () async {
    final occupied = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => occupied.close(force: true));
    container.dispose();
    container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiServerPortProvider.overrideWithValue(occupied.port),
      ],
    );
    await container.read(apiServerEnabledProvider.notifier).select(true);
    await expectLater(
      container.read(embeddedApiServerProvider.future),
      throwsA(isA<SocketException>()),
    );
  });

  test('requires a connected session and never closes its transport', () async {
    await start();
    final (status, body) = await request('GET', '/api/v1/machine');
    expect(status, 503);
    expect(jsonDecode(utf8.decode(body))['error'], 'machine_unavailable');
    await session().connect('COM-TEST');
    final opened = transportCreations;
    expect((await request('GET', '/api/v1/designs?storage=module')).$1, 200);
    expect(machine.isOpen, isTrue);
    expect(transportCreations, opened);
    await session().disconnect();
    expect((await request('GET', '/api/v1/machine')).$1, 503);
    expect((await request('GET', '/api/v1/status')).$1, 200);
  });

  test(
    'reserves the session against API and UI operations until complete',
    () async {
      await session().connect('COM-TEST');
      await start();
      final release = Completer<void>();
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      final active = session().runApiOperation((_) => release.future);
      expect(container.read(machineSessionProvider).busy, isTrue);
      final before = machine.commandLog.length;
      final (status, body) = await request(
        'GET',
        '/api/v1/designs?storage=module',
      );
      expect(status, 409);
      expect(jsonDecode(utf8.decode(body))['error'], 'machine_busy');
      expect((await request('GET', '/api/v1/status')).$1, 200);

      final file = EmbroideryFile(fileName: 'Flower');
      const storage = StorageLocation.embroideryModuleMemory;
      await session().refresh();
      expect(await session().download(storage, file), isNull);
      expect(await session().delete(storage, file), isFalse);
      expect(
        (await session().upload(
          storage,
          'New',
          Uint8List.fromList([1, 1]),
        )).success,
        isFalse,
      );
      expect((await session().readMemory(0))?.success, isFalse);
      expect(await session().readMemoryRange(0, 32), isNull);
      expect(await session().memorySum(0, 32), isNull);
      expect(await session().dumpMemory(start: 0, end: 32), isNull);
      await session().disconnect();
      expect(container.read(machineSessionProvider).isConnected, isTrue);
      expect(machine.commandLog.length, before);
      release.complete();
      await active;
      expect(container.read(machineSessionProvider).busy, isFalse);
      expect((await request('GET', '/api/v1/designs?storage=module')).$1, 200);
      await expectLater(
        session().runApiOperation<void>(
          (_) async => throw StateError('failed'),
        ),
        throwsStateError,
      );
      expect(container.read(machineSessionProvider).busy, isFalse);
    },
  );

  test(
    'does not interrupt in-flight UI refreshes or background memory reads',
    () async {
      await session().connect('COM-TEST');
      final busyError = isA<MachineConnectionException>().having(
        (error) => error.code,
        'code',
        'machine_busy',
      );
      final refresh = session().refresh();
      await expectLater(
        session().runApiOperation((_) async {}),
        throwsA(busyError),
      );
      await refresh;
      final memory = session().readMemoryRange(0, 32);
      expect(container.read(machineSessionProvider).busy, isFalse);
      await expectLater(
        session().runApiOperation((_) async {}),
        throwsA(busyError),
      );
      await memory;
      await session().runApiOperation((_) async {});
    },
  );

  test(
    'serves cached previews and reads the machine on a cache miss',
    () async {
      seedDesign();
      await session().connect('COM-TEST');
      final file = container.read(machineSessionProvider).moduleFiles.single;
      expect(file.previewImageData?.first, 0x80);
      machine.memory[0x02452E] = 0x40;
      await start();
      const path = '/api/v1/preview?storage=module&name=Flower';
      final (status, preview) = await request('GET', path);
      expect(status, 200);
      expect(preview, [0x80, ...List.filled(557, 0)]);
      file.previewImageData = null;
      expect((await request('GET', path)).$2, [0x40, ...List.filled(557, 0)]);
    },
  );

  test(
    'API deletion refreshes UI files before releasing the session',
    () async {
      seedDesign();
      machine.functionStatus = (function) {
        if (function == 0x0801) machine.memory[0x024080] = 0;
        return null;
      };
      await session().connect('COM-TEST');
      expect(container.read(machineSessionProvider).moduleFiles, hasLength(1));
      await start();
      expect(
        (await request(
          'DELETE',
          '/api/v1/design?storage=module&name=Flower',
        )).$1,
        204,
      );
      expect(container.read(machineSessionProvider).busy, isFalse);
      expect(container.read(machineSessionProvider).moduleFiles, isEmpty);
      expect(machine.isOpen, isTrue);
    },
  );
  test(
    'disabling the listener lets an accepted upload finish and refresh',
    () async {
      await session().connect('COM-TEST');
      await start();
      final release = machine.releaseSave = Completer<void>();
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      machine.functionStatus = (function) {
        if (function == 0x0201) {
          machine.memory[0x024080] = 1;
          machine.memory[0x0240B9] = 0x84;
        }
        return null;
      };
      final (accepted, body) = await request(
        'POST',
        '/api/v1/designs?storage=module&name=Flower',
        exp: [1, 1, 10, 0],
      );
      expect(accepted, 202);
      expect(jsonDecode(utf8.decode(body))['statusUrl'], '/api/v1/uploads/1');
      await machine.saving.future.timeout(const Duration(seconds: 2));
      expect((await request('GET', '/api/v1/designs?storage=module')).$1, 409);
      await container.read(apiServerEnabledProvider.notifier).select(false);
      expect(await container.read(embeddedApiServerProvider.future), isNull);
      expect(container.read(machineSessionProvider).busy, isTrue);
      expect(machine.isOpen, isTrue);
      final idle = Completer<void>();
      final subscription = container.listen(machineSessionProvider, (_, next) {
        if (!next.busy && !idle.isCompleted) idle.complete();
      });
      addTearDown(subscription.close);
      release.complete();
      await idle.future.timeout(const Duration(seconds: 2));
      final state = container.read(machineSessionProvider);
      expect(state.isConnected, isTrue);
      expect(state.moduleFiles.single.fileName, 'Flower');
      expect(state.moduleFiles.single.previewImageData, hasLength(558));
      expect(machine.isOpen, isTrue);
    },
  );
}

class _RealHttpOverrides extends HttpOverrides {}

class _PausableMachine extends FakeMachine {
  final saving = Completer<void>();
  Completer<void>? releaseSave;

  @override
  Future<void> send(Uint8List data) async {
    if (releaseSave != null &&
        !saving.isCompleted &&
        functionLog.isNotEmpty &&
        functionLog.last == 0x0201) {
      saving.complete();
      await releaseSave!.future;
    }
    await super.send(data);
  }
}
