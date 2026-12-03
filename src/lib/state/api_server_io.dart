import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../server/api_server.dart';
import '../server/machine_connection.dart';
import 'preferences.dart';
import 'session.dart';

final apiServerSupported =
    Platform.isWindows || Platform.isLinux || Platform.isMacOS;

final apiServerPortProvider = Provider<int>((ref) => 8090);

final embeddedApiServerProvider = FutureProvider<Uri?>(retry: (_, _) => null, (
  ref,
) async {
  if (!apiServerSupported || !ref.watch(apiServerEnabledProvider)) return null;
  final session = ref.read(machineSessionProvider.notifier);
  HttpServer? listener;
  var stopped = false;
  ref.onDispose(() {
    stopped = true;
    if (listener case final server?) unawaited(_close(server));
  });
  final api = ApiServer.session(
    runWithSession: <T>(operation, {bool refreshFiles = false}) {
      if (stopped) {
        throw const MachineConnectionException(
          'api_disabled',
          'The API server is disabled.',
          status: 503,
        );
      }
      return session.runApiOperation(operation, refreshFiles: refreshFiles);
    },
    cachedPreview: session.cachedPreview,
    log: (message) => debugPrint('API: $message'),
  );
  final server = await api.listen(
    InternetAddress.loopbackIPv4,
    ref.watch(apiServerPortProvider),
  );
  listener = server;
  if (stopped) {
    await server.close(force: true);
    return null;
  }
  return Uri(scheme: 'http', host: '127.0.0.1', port: server.port);
});

Future<void> _close(HttpServer server) async {
  try {
    await server.close(force: true);
  } on IOException catch (error) {
    debugPrint('Could not close the API server: $error');
  }
}
