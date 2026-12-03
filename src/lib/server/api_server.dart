import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../domain/exp/exp_preview.dart';
import '../domain/exp/exp_writer.dart';
import '../domain/models/embroidery_file.dart';
import '../domain/models/enums.dart';
import '../domain/models/firmware_info.dart';
import '../protocol/machine_controller.dart';
import 'machine_connection.dart';

typedef MachineOperationRunner =
    Future<T> Function<T>(
      Future<T> Function(MachineController) operation, {
      bool refreshFiles,
    });

/// HTTP access to a locally attached machine or an optional network relay.
class ApiServer {
  ApiServer({
    required this.connectToMachine,
    this.token,
    this.log,
    this.controllerTiming = const ControllerTiming(),
  }) : runWithSession = null,
       cachedPreview = null;

  /// Borrows an existing connection without opening or closing its transport.
  ApiServer.session({
    required this.runWithSession,
    this.cachedPreview,
    this.token,
    this.log,
  }) : connectToMachine = null,
       controllerTiming = const ControllerTiming();

  final MachineConnection Function()? connectToMachine;
  final MachineOperationRunner? runWithSession;
  final Uint8List? Function(StorageLocation, EmbroideryFile)? cachedPreview;
  final String? token;
  final void Function(String message)? log;
  final ControllerTiming controllerTiming;

  static const _maxExpBytes = 256 * 1024;
  static const _maxJobs = 32;
  static final _validName = RegExp(r'^[ -~]{1,31}$');

  final _jobs = <int, _UploadJob>{};
  int _nextJob = 1;
  bool _busy = false;
  Completer<void>? _operationDone;

  /// Allows shutdown to wait for an accepted upload, whose HTTP 202 is already sent.
  Future<void> get whenIdle => _operationDone?.future ?? Future<void>.value();

  Future<HttpServer> listen(InternetAddress address, int port) async {
    if (!address.isLoopback && (token == null || token!.isEmpty)) {
      throw ArgumentError(
        'Set EMBROIDERY_API_TOKEN for a non-loopback listener.',
      );
    }
    final server = await HttpServer.bind(address, port);
    server.listen((request) {
      final elapsed = Stopwatch()..start();
      final label = '${request.method} ${jsonEncode(request.uri.path)}';
      unawaited(
        request.response.done.then<void>(
          (_) => log?.call(
            '$label HTTP ${request.response.statusCode} ${elapsed.elapsedMilliseconds} ms',
          ),
          onError: (Object error) => log?.call(
            '$label connection closed ${elapsed.elapsedMilliseconds} ms',
          ),
        ),
      );
      // Tokenless loopback access must not be exposed through DNS rebinding
      // or requests originating from another website.
      if (address.isLoopback && (token == null || token!.isEmpty)) {
        final origins = request.headers['origin'];
        final origin = origins?.singleOrNull;
        final originUri = origin == null ? null : Uri.tryParse(origin);
        final host = request.requestedUri.host;
        const localHosts = ['localhost', '127.0.0.1', '::1', '[::1]'];
        if ((origins != null && origins.length != 1) ||
            !localHosts.contains(host) ||
            (origin != null &&
                (originUri == null ||
                    originUri.scheme != 'http' ||
                    originUri.host != host ||
                    originUri.port != server.port))) {
          unawaited(
            _json(request.response, 403, {
              'error': 'forbidden_origin',
              'message': 'Local API requests must come from this host.',
            }),
          );
          return;
        }
      }
      unawaited(_handle(request));
    });
    return server;
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    _UploadJob? job;
    try {
      if (token != null &&
          token!.isNotEmpty &&
          request.headers[HttpHeaders.authorizationHeader]?.singleOrNull !=
              'Bearer $token') {
        response.headers.set(HttpHeaders.wwwAuthenticateHeader, 'Bearer');
        throw const _ApiError(
          401,
          'unauthorized',
          'A bearer token is required.',
        );
      }
      final path = request.uri.path;
      final method = request.method;
      if (method == 'GET' && path == '/') {
        return await _json(response, 200, {
          'name': 'Embroidery Communicator API',
          'statusUrl': '/api/v1/status',
          'machineUrl': '/api/v1/machine',
          'designsUrl': '/api/v1/designs?storage=module',
        });
      }
      if (method == 'GET' && path == '/api/v1/status') {
        return await _json(response, 200, {'status': 'running', 'busy': _busy});
      }
      if (method == 'GET' && path.startsWith('/api/v1/uploads/')) {
        final id = int.tryParse(request.uri.pathSegments.last);
        final found = path == '/api/v1/uploads/$id' ? _jobs[id] : null;
        if (found == null) {
          throw const _ApiError(404, 'job_not_found', 'Upload job not found.');
        }
        return await _json(response, 200, found.toJson());
      }

      if (method == 'GET' && path == '/api/v1/machine') {
        final firmware = await _withMachine((c) => c.readAllFirmwareInfo());
        if (firmware == null) {
          throw const _ApiError(
            502,
            'machine_unavailable',
            'Could not read firmware.',
          );
        }
        return await _json(response, 200, {
          'sewingMachine': _firmware(firmware.sewingMachine),
          'embroideryModule': _firmware(firmware.embroideryModule),
        });
      }

      if (path == '/api/v1/designs' && method == 'POST') {
        final storage = _storage(request.uri);
        final name = _name(request.uri);
        final overwrite = switch (request.uri.queryParameters['overwrite']) {
          null || 'false' => false,
          'true' => true,
          _ => throw const _ApiError(
            400,
            'invalid_overwrite',
            'Use true or false.',
          ),
        };
        final data = await _readExp(request);
        final file = EmbroideryFile(
          fileName: name,
          fileData: data,
          previewImageData: ExpPreview.generatePreviewImage(data),
        );
        await _withMachine((controller) async {
          final previous = await _findDesign(controller, storage, name);
          if (previous != null && !overwrite) {
            throw const _ApiError(
              409,
              'name_exists',
              'A design with this name already exists.',
            );
          }
          final current = _UploadJob(
            _nextJob++,
            name,
            controller.createMainDataBlock(file).length +
                controller.createPreviewDataBlock(file).length,
          );
          job = current;
          if (_jobs.length == _maxJobs) _jobs.remove(_jobs.keys.first);
          _jobs[current.id] = current;
          final statusPath = '/api/v1/uploads/${current.id}';
          response.headers.set(HttpHeaders.locationHeader, statusPath);
          await _json(response, 202, {
            'id': current.id,
            'statusUrl': statusPath,
          });

          if (previous != null) {
            current.state = 'deleting';
            if (!await controller.deleteEmbroideryFile(
              storage,
              previous.fileId,
            )) {
              throw const _ApiError(
                502,
                'delete_failed',
                'Could not delete the existing design.',
              );
            }
          }
          current.state = 'preparing';
          final result = await controller.writeEmbroideryFile(
            file,
            storage,
            progress: current.updateProgress,
          );
          if (!result.success) {
            final message =
                result.errorMessage ?? 'Machine rejected the upload.';
            if (current.state == 'saving') {
              throw _ApiError(502, 'outcome_unknown', message);
            }
            throw _ApiError(502, 'upload_failed', message);
          }
        }, refreshFiles: true);
        job!.state = 'saved';
        return;
      }

      if (path == '/api/v1/designs' && method == 'GET') {
        final storage = _storage(request.uri);
        final files = await _withMachine((c) => _list(c, storage));
        return await _json(response, 200, {
          'designs': [
            for (final file in files)
              {'name': file.fileName, 'readOnly': file.isReadOnly},
          ],
        });
      }

      if ((path == '/api/v1/design' &&
              (method == 'GET' || method == 'DELETE')) ||
          (path == '/api/v1/preview' && method == 'GET')) {
        final storage = _storage(request.uri);
        final name = _name(request.uri);
        final bytes = await _withMachine((controller) async {
          final file = await _findDesign(controller, storage, name);
          if (file == null) {
            throw const _ApiError(404, 'design_not_found', 'Design not found.');
          }
          if (method == 'DELETE') {
            if (!await controller.deleteEmbroideryFile(storage, file.fileId)) {
              throw const _ApiError(
                502,
                'delete_failed',
                'Could not delete the design.',
              );
            }
            return null;
          }
          final data = path == '/api/v1/preview'
              ? cachedPreview?.call(storage, file) ??
                    await controller.readEmbroideryFilePreview(
                      storage,
                      file.fileId,
                    )
              : (await controller.readEmbroideryFile(
                  storage,
                  file.fileId,
                ))?.fileData;
          if (data == null) {
            throw const _ApiError(
              502,
              'read_failed',
              'Could not read the design.',
            );
          }
          return path == '/api/v1/preview'
              ? data
              : ExpWriter.stripTrailingStop(data);
        }, refreshFiles: method == 'DELETE');
        if (bytes == null) {
          response.statusCode = 204;
        } else {
          response.headers.contentType = ContentType.binary;
          response.add(bytes);
        }
        await response.close();
        return;
      }

      throw const _ApiError(404, 'not_found', 'Unknown API endpoint.');
    } on _ApiError catch (error) {
      if (job case final current?) {
        current.fail(error);
      } else {
        await _json(response, error.status, error.toJson());
      }
    } on IOException {
      const error = _ApiError(
        502,
        'connection_unavailable',
        'Could not communicate with the machine connection.',
      );
      if (job case final current?) {
        current.fail(
          current.state == 'saving'
              ? const _ApiError(
                  502,
                  'outcome_unknown',
                  'The connection disconnected during save.',
                )
              : error,
        );
      } else {
        await _json(response, error.status, error.toJson());
      }
    } catch (error, stack) {
      stderr.writeln('$error\n$stack');
      const failure = _ApiError(
        500,
        'internal_error',
        'The operation could not be completed.',
      );
      if (job case final current?) {
        current.fail(failure);
      } else {
        await _json(response, failure.status, failure.toJson());
      }
    } finally {
      if (job case final current?) {
        log?.call(
          'Upload ${current.id}: ${current.state}'
          '${current.error == null ? "" : " (${current.error!.code})"}',
        );
      }
    }
  }

  Future<T> _withMachine<T>(
    Future<T> Function(MachineController) operation, {
    bool refreshFiles = false,
  }) async {
    if (_busy) {
      throw const _ApiError(
        409,
        'machine_busy',
        'The machine is already in use.',
      );
    }
    _busy = true;
    _operationDone = Completer<void>();
    try {
      if (runWithSession case final run?) {
        return await run(operation, refreshFiles: refreshFiles);
      }
      final connection = connectToMachine!();
      try {
        final engine = await connection.open();
        return await operation(
          MachineController(engine, timing: controllerTiming),
        );
      } finally {
        try {
          await connection.close();
        } catch (error) {
          stderr.writeln('Could not close the machine connection: $error');
        }
      }
    } on MachineConnectionException catch (error) {
      throw _ApiError(error.status, error.code, error.message);
    } finally {
      _busy = false;
      _operationDone!.complete();
    }
  }

  static Future<List<EmbroideryFile>> _list(
    MachineController controller,
    StorageLocation storage,
  ) async {
    final files = await controller.readEmbroideryFiles(storage);
    if (files == null) {
      throw const _ApiError(
        502,
        'directory_unavailable',
        'Could not read the storage directory.',
      );
    }
    return files;
  }

  static Future<EmbroideryFile?> _findDesign(
    MachineController controller,
    StorageLocation storage,
    String name,
  ) async {
    final files = await _list(controller, storage);
    final matches = files.where(
      (file) => file.fileName.toLowerCase() == name.toLowerCase(),
    );
    if (matches.length > 1) {
      throw const _ApiError(
        409,
        'ambiguous_name',
        'More than one design has this name.',
      );
    }
    return matches.firstOrNull;
  }

  static StorageLocation _storage(Uri uri) =>
      switch (uri.queryParameters['storage']) {
        'module' => StorageLocation.embroideryModuleMemory,
        'card' => StorageLocation.pcCard,
        _ => throw const _ApiError(
          400,
          'invalid_storage',
          'Specify storage=module or storage=card.',
        ),
      };

  static String _name(Uri uri) {
    final name = uri.queryParameters['name'];
    if (name == null || name != name.trim() || !_validName.hasMatch(name)) {
      throw const _ApiError(
        400,
        'invalid_name',
        'Use 1–31 printable ASCII characters without surrounding spaces.',
      );
    }
    return name;
  }

  static Future<Uint8List> _readExp(HttpRequest request) async {
    if (request.headers.contentType?.mimeType != ContentType.binary.mimeType) {
      throw const _ApiError(
        415,
        'invalid_content_type',
        'Send EXP bytes as application/octet-stream.',
      );
    }
    const tooLarge = _ApiError(
      413,
      'file_too_large',
      'EXP files are limited to 256 KiB.',
    );
    if (request.contentLength > _maxExpBytes) throw tooLarge;
    final data = BytesBuilder(copy: false);
    await for (final chunk in request) {
      if (data.length + chunk.length > _maxExpBytes) throw tooLarge;
      data.add(chunk);
    }
    if (data.isEmpty || data.length.isOdd) {
      throw const _ApiError(
        400,
        'invalid_exp',
        'EXP must contain a non-empty sequence of byte pairs.',
      );
    }
    return data.takeBytes();
  }

  static Map<String, Object?>? _firmware(FirmwareInfo? info) => info == null
      ? null
      : {
          'version': info.version,
          'manufacturer': info.manufacturer,
          'pcCardInserted': info.pcCardInserted,
        };

  static Future<void> _json(
    HttpResponse response,
    int status,
    Object body,
  ) async {
    response.statusCode = status;
    response.headers.contentType = ContentType.json;
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    response.write(jsonEncode(body));
    await response.close();
  }
}

class _ApiError implements Exception {
  const _ApiError(this.status, this.code, this.message);

  final int status;
  final String code;
  final String message;

  Map<String, String> toJson() => {'error': code, 'message': message};
}

class _UploadJob {
  _UploadJob(this.id, this.name, this.bytesTotal);

  final int id;
  final String name;
  final int bytesTotal;
  String state = 'preparing';
  int _blocksDone = 0;
  int _completedBytes = 0;
  int bytesTransferred = 0;
  _ApiError? error;

  // The controller reports progress separately for the design and its preview.
  void updateProgress(int written, int total) {
    state = 'transferring';
    bytesTransferred = _completedBytes + written;
    if (written == total) {
      _completedBytes += total;
      if (++_blocksDone == 2) state = 'saving';
    }
  }

  void fail(_ApiError failure) {
    state = 'failed';
    error = failure;
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'state': state,
    'bytesTransferred': bytesTransferred,
    'bytesTotal': bytesTotal,
    if (error case final failure?) ...failure.toJson(),
  };
}
