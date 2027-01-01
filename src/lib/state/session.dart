import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/exp/exp_parser.dart';
import '../domain/models/embroidery_file.dart';
import '../domain/models/enums.dart';
import '../domain/models/firmware_info.dart';
import '../domain/models/firmware_image.dart';
import '../domain/models/firmware_package.dart';
import '../domain/models/machine_settings.dart';
import '../domain/models/stitch.dart';
import '../domain/models/upper_tension.dart';
import '../domain/sewing/sewing_design.dart';
import '../l10n/app_localizations.dart';
import '../l10n/platform_localizations.dart';
import '../protocol/application_burner.dart';
import '../protocol/command_result.dart';
import '../protocol/firmware_transfer.dart';
import '../protocol/machine_controller.dart';
import '../protocol/protocol_engine.dart';
import '../protocol/protocol_timing.dart';
import '../protocol/relay/relay_connection.dart';
import '../protocol/relay/relay_engine.dart';
import '../protocol/relay/tcp_relay_connection.dart';
import '../protocol/relay/traffic_tap_connection.dart';
import '../protocol/serial_protocol_engine.dart';
import '../protocol/xystitch/xystitch_job.dart';
import '../protocol/xystitch/xystitch_link.dart';
import '../services/application_firmware.dart';
import '../services/traffic_log.dart';
import '../server/machine_connection.dart';
import '../transport/serial_transport.dart';
import '../transport/traffic_tap.dart';
import '../transport/transport.dart';
import 'port_providers.dart';
import 'preferences.dart';

/// Creates a serial [Transport] for a port. Overridable in tests.
typedef TransportFactory = Transport Function(String port, {int baudRate});

final transportFactoryProvider = Provider<TransportFactory>(
  (ref) =>
      (port, {int baudRate = 19200}) =>
          createSerialTransport(port, baudRate: baudRate),
);

final protocolTimingProvider = Provider<ProtocolTiming>(
  (ref) => const ProtocolTiming(),
);

final controllerTimingProvider = Provider<ControllerTiming>(
  (ref) => const ControllerTiming(),
);

final xystitchTimingProvider = Provider<XystitchTiming>(
  (ref) => const XystitchTiming(),
);

/// Shared live-traffic log fed by the transport taps.
final trafficLogProvider = Provider<TrafficLog>((ref) {
  final log = TrafficLog();
  ref.onDispose(log.dispose);
  return log;
});

/// Baud rates attempted when connecting, in order. Covers the same set the
/// official `RF?` auto-detect cycles (4800/19200/57600/115200); the common
/// defaults are tried first so a healthy machine connects quickly.
const List<int> _connectBauds = [19200, 57600, 115200, 4800];

/// Designs are sewn at the machine's own rate, whatever the connection uses.
/// Blocks arrive with no flow control while the machine is sewing, and this is
/// the rate that has been proven on a real one; a full block takes 0.13 s.
const int _sewingBaud = 19200;

/// The slowest rate a 256 byte page of the embroidery module comes through at.
/// The sewing machine passes the module's bytes on, and takes them in at 57600
/// baud whatever the rate to the computer is. It can keep only 111 that it has
/// not passed on yet, so at 19200 a page loses some in the middle. The 32 byte
/// reads fit, but those don't show 0x204000-0x207FFF.
const int _modulePageBaud = 57600;

/// Immutable snapshot of the machine session for the UI.
class MachineSessionState {
  final ConnectionState status;
  final String? message;
  final FirmwareInfo? sewing;
  final FirmwareInfo? module;

  /// There is a module, but the sewing machine shows its sewing screens and
  /// gives no access to it until the embroidery key is pressed.
  final bool modulePutAway;
  final List<EmbroideryFile> moduleFiles;
  final List<EmbroideryFile> pcCardFiles;
  final bool busy;

  /// Current machine baud rate, including rates reported by a relay.
  final int? baudRate;

  const MachineSessionState({
    this.status = ConnectionState.disconnected,
    this.message,
    this.sewing,
    this.module,
    this.modulePutAway = false,
    this.moduleFiles = const [],
    this.pcCardFiles = const [],
    this.busy = false,
    this.baudRate,
  });

  bool get isConnected => status == ConnectionState.connected;
  bool get isConnecting => status == ConnectionState.connecting;
  bool get isError => status == ConnectionState.error;

  MachineSessionState copyWith({
    ConnectionState? status,
    String? message,
    FirmwareInfo? sewing,
    FirmwareInfo? module,
    bool? modulePutAway,
    List<EmbroideryFile>? moduleFiles,
    List<EmbroideryFile>? pcCardFiles,
    bool? busy,
    int? baudRate,
  }) {
    return MachineSessionState(
      status: status ?? this.status,
      message: message ?? this.message,
      sewing: sewing ?? this.sewing,
      module: module ?? this.module,
      modulePutAway: modulePutAway ?? this.modulePutAway,
      moduleFiles: moduleFiles ?? this.moduleFiles,
      pcCardFiles: pcCardFiles ?? this.pcCardFiles,
      busy: busy ?? this.busy,
      baudRate: baudRate ?? this.baudRate,
    );
  }
}

final machineSessionProvider =
    NotifierProvider<MachineSessionNotifier, MachineSessionState>(
      MachineSessionNotifier.new,
    );

/// Owns the transport/engine/controller lifecycle and the connection flow.
class MachineSessionNotifier extends Notifier<MachineSessionState> {
  AppLocalizations get _l10n => resolveAppLocalizations(ref);

  MachineController? _controller;
  Future<void> Function()? _cleanup;

  /// The serial port of the connection; null for a relay.
  String? _port;
  bool _firmwareActive = false;
  bool _firmwareCancelled = false;
  bool _sewing = false;
  bool _apiActive = false;
  int _memoryOperations = 0;

  MachineController? get controller => _controller;

  /// A job has the port to itself for as long as it takes.
  bool get _portHeld => _firmwareActive || _sewing;

  Future<T> runApiOperation<T>(
    Future<T> Function(MachineController) operation, {
    bool refreshFiles = false,
  }) async {
    final controller = _controller;
    if (!state.isConnected || controller == null) {
      throw MachineConnectionException(
        'machine_unavailable',
        _l10n.notConnected,
        status: 503,
      );
    }
    if (state.busy || _apiActive || _memoryOperations > 0) {
      throw MachineConnectionException(
        'machine_busy',
        _l10n.machineBusy,
        status: 409,
      );
    }
    _apiActive = true;
    state = state.copyWith(busy: true);
    try {
      return await operation(controller);
    } finally {
      try {
        if (refreshFiles && ref.mounted) await _refresh();
      } finally {
        _apiActive = false;
        if (ref.mounted) {
          state = state.copyWith(busy: false, message: _l10n.ready);
        }
      }
    }
  }

  Uint8List? cachedPreview(StorageLocation storage, EmbroideryFile file) {
    final files = storage == StorageLocation.pcCard
        ? state.pcCardFiles
        : state.moduleFiles;
    return files
        .where(
          (cached) =>
              cached.fileId == file.fileId &&
              cached.fileName == file.fileName &&
              cached.fileAttributes == file.fileAttributes,
        )
        .firstOrNull
        ?.previewImageData;
  }

  bool get _blockedByApi {
    if (!_apiActive) return false;
    state = state.copyWith(message: _l10n.machineBusy);
    return true;
  }

  @override
  MachineSessionState build() {
    ref.onDispose(_teardown);
    return const MachineSessionState();
  }

  /// Connects to [port], detecting the baud rate, then loads info and files.
  Future<void> connect(String port) async {
    if (state.status == ConnectionState.connecting || state.isConnected) return;
    if (_portHeld) return;
    state = state.copyWith(
      status: ConnectionState.connecting,
      message: _l10n.connecting,
    );

    ref.read(trafficLogProvider)
      ..resetCounters()
      ..isRelay = false;
    final factory = ref.read(transportFactoryProvider);
    final timing = ref.read(protocolTimingProvider);
    for (final baud in _connectBauds) {
      final transport = TrafficTap(
        factory(port, baudRate: baud),
        ref.read(trafficLogProvider),
      );
      try {
        await transport.open();
      } catch (_) {
        continue;
      }
      final engine = SerialProtocolEngine(transport, timing: timing);
      engine.attach();
      final reset = await engine.protocolReset();
      if (reset.success) {
        _cleanup = () async {
          await engine.detach();
          await transport.close();
        };
        _controller = MachineController(
          engine,
          timing: ref.read(controllerTimingProvider),
        );
        _port = port;
        state = state.copyWith(
          status: ConnectionState.connected,
          message: _l10n.connectedAtBaud(baud),
          baudRate: baud,
          busy: true,
        );
        if (!await _applyPreferredBaud()) {
          if (state.isConnected) {
            final message = state.message;
            await refresh();
            state = state.copyWith(message: message);
          }
          return;
        }
        await refresh();
        return;
      }
      await engine.detach();
      await transport.close();
    }

    state = MachineSessionState(
      status: ConnectionState.error,
      message: _l10n.noMachineFound,
    );
  }

  /// Connects to an embroidery relay. Uses raw TCP on desktop or a WebSocket
  /// (when [useWebSocket] is set, or on web where TCP is unavailable).
  Future<void> connectNetwork(
    String host,
    int port, {
    bool useWebSocket = false,
  }) async {
    final RelayConnection base = useWebSocket
        ? WebSocketRelayConnection('ws://$host:$port')
        : createTcpRelayConnection(host, port);
    await _connectRelay(base, host);
  }

  /// Connects to an embroidery relay using a full WebSocket URL (e.g. from the
  /// hosted server config).
  Future<void> connectRelayUrl(String wsUrl) =>
      _connectRelay(WebSocketRelayConnection(wsUrl), wsUrl);

  Future<void> _connectRelay(RelayConnection base, String label) async {
    if (state.status == ConnectionState.connecting || state.isConnected) return;
    if (_portHeld) return;
    state = state.copyWith(
      status: ConnectionState.connecting,
      message: _l10n.connectingTo(label),
    );

    ref.read(trafficLogProvider)
      ..resetCounters()
      ..isRelay = true;
    final RelayConnection connection = TrafficTapConnection(
      base,
      ref.read(trafficLogProvider),
    );
    try {
      await connection.connect();
    } catch (e) {
      state = MachineSessionState(
        status: ConnectionState.error,
        message: _l10n.relayUnreachable('$e'),
      );
      return;
    }

    final engine = RelayEngine(connection);
    engine.attach();
    final reset = await engine.protocolReset();
    if (!reset.success) {
      await engine.detach();
      await connection.close();
      state = MachineSessionState(
        status: ConnectionState.error,
        message: _l10n.relayNoResponse,
      );
      return;
    }

    _cleanup = () async {
      await engine.detach();
      await connection.close();
    };
    _controller = MachineController(
      engine,
      timing: ref.read(controllerTimingProvider),
    );
    state = state.copyWith(
      status: ConnectionState.connected,
      message: _l10n.connectedTo(label),
      busy: true,
    );
    final rate = await engine.readBaudRate();
    if (!rate.success) {
      state = state.copyWith(busy: false, message: rate.errorMessage);
      return;
    }
    state = state.copyWith(baudRate: int.parse(rate.response!));
    if (!await _applyPreferredBaud()) {
      if (state.isConnected) {
        final message = state.message;
        await refresh();
        state = state.copyWith(message: message);
      }
      return;
    }
    await refresh();
  }

  Future<CommandResult> selectBaudRate(int baud) async {
    if (state.busy || state.isConnecting || _portHeld) {
      return CommandResult.failure(_l10n.waitBeforeBaudChange);
    }
    try {
      await ref.read(preferredBaudRateProvider.notifier).select(baud);
    } catch (error) {
      state = state.copyWith(message: _l10n.saveBaudError('$error'));
      return CommandResult.failure(state.message!);
    }
    if (!state.isConnected || baud == 0 || baud == state.baudRate) {
      return CommandResult.ok();
    }
    state = state.copyWith(busy: true, message: _l10n.changingBaud);
    if (!await _applyPreferredBaud()) {
      return CommandResult.failure(state.message!);
    }
    await refresh();
    return CommandResult.ok();
  }

  Future<bool> _applyPreferredBaud() async {
    final baud = ref.read(preferredBaudRateProvider);
    if (baud == 0 || baud == state.baudRate) return true;
    final engine = _controller!.engine;
    if (engine is RelayEngine && !engine.supportsBaudChange) {
      state = state.copyWith(busy: false, message: _l10n.updateRelayForBaud);
      return false;
    }
    CommandResult result;
    try {
      result = switch (engine) {
        SerialProtocolEngine serial => await serial.changeBaudRate(
          baud,
          revertTo: state.baudRate,
        ),
        RelayEngine relay => await relay.changeBaudRate(baud),
        _ => CommandResult.failure(_l10n.cannotChangeBaud),
      };
    } catch (error) {
      result = CommandResult.failure(_l10n.baudChangeError('$error'));
    }
    if (!result.success) {
      // The machine would not take the new rate, but the link is still up at
      // the rate it connected at. Keep it. The preference is remembered, so
      // tearing the connection down here would happen again on every connect
      // and leave no way back to a working one from inside the app.
      state = state.copyWith(
        busy: false,
        message: _l10n.stillConnected(
          '${result.errorMessage}',
          '${state.baudRate}',
        ),
      );
      return false;
    }
    state = state.copyWith(baudRate: baud);
    return true;
  }

  /// Reads firmware and file listings from the machine.
  Future<void> refresh() async {
    if (_blockedByApi) return;
    await _refresh();
  }

  Future<void> _refresh() async {
    if (_portHeld) return;
    final controller = _controller;
    if (controller == null) return;
    state = state.copyWith(
      busy: true,
      message: _l10n.readingMachine,
      moduleFiles: const [],
      pcCardFiles: const [],
    );

    final firmware = await controller.readAllFirmwareInfo();
    final pcCard = firmware?.embroideryModule?.pcCardInserted ?? false;
    state = state.copyWith(
      sewing: firmware?.sewingMachine,
      module: firmware?.embroideryModule,
      modulePutAway: firmware?.modulePutAway ?? false,
    );

    // Publish each file as it arrives so names and thumbnails appear
    // incrementally instead of only after the whole listing is downloaded.
    final moduleFiles = <EmbroideryFile>[];
    await controller.readEmbroideryFiles(
      StorageLocation.embroideryModuleMemory,
      loadPreviews: true,
      onFileLoaded: (file) {
        _upsertFile(moduleFiles, file);
        state = state.copyWith(moduleFiles: List.of(moduleFiles));
      },
    );

    final pcFiles = <EmbroideryFile>[];
    if (pcCard) {
      await controller.readEmbroideryFiles(
        StorageLocation.pcCard,
        loadPreviews: true,
        onFileLoaded: (file) {
          _upsertFile(pcFiles, file);
          state = state.copyWith(pcCardFiles: List.of(pcFiles));
        },
      );
    }

    state = state.copyWith(
      moduleFiles: List.of(moduleFiles),
      pcCardFiles: List.of(pcFiles),
      busy: false,
      message: _l10n.ready,
    );
  }

  /// Reads the PC card again and nothing else, for when it has been changed
  /// while connected. False if the card could not be read; a disconnection in
  /// the meantime is not a failure.
  Future<bool> refreshPcCard() async {
    if (_blockedByApi || _portHeld || state.busy) return false;
    final controller = _controller;
    if (controller == null) return false;
    state = state.copyWith(
      busy: true,
      message: _l10n.readingMachine,
      pcCardFiles: const [],
    );

    // Nothing read may be published once the machine has been disconnected.
    bool current() => identical(_controller, controller);
    var ok = false;
    try {
      final inserted = await controller.readPcCardInserted();
      if (!current()) return true;
      if (inserted != null) {
        state = state.copyWith(
          module: state.module?.copyWith(pcCardInserted: inserted),
        );
      }
      if (inserted ?? false) {
        final files = <EmbroideryFile>[];
        final listed = await controller.readEmbroideryFiles(
          StorageLocation.pcCard,
          loadPreviews: true,
          onFileLoaded: (file) {
            if (!current()) return;
            _upsertFile(files, file);
            state = state.copyWith(pcCardFiles: List.of(files));
          },
        );
        ok = listed != null;
      } else {
        ok = inserted != null;
      }
    } catch (_) {
      // The port went away in the middle of a command.
      ok = false;
    } finally {
      if (current()) {
        state = state.copyWith(busy: false, message: _l10n.ready);
      }
    }
    return ok || !current();
  }

  /// Inserts [file] into [list] or replaces the existing entry with the same
  /// id (the name arrives first, then the same file again with its thumbnail).
  static void _upsertFile(List<EmbroideryFile> list, EmbroideryFile file) {
    final index = list.indexWhere((f) => f.fileId == file.fileId);
    if (index >= 0) {
      list[index] = file;
    } else {
      list.add(file);
    }
  }

  /// Why the last [download] failed, for reports. In English.
  String? downloadError;

  /// Downloads a file's full contents (main + extra data). Null if it could
  /// not be read, or if the machine is busy: the names are shown long before
  /// the last thumbnail is in, and a file cannot be read until then.
  Future<EmbroideryFile?> download(
    StorageLocation location,
    EmbroideryFile file,
  ) => _download(
    file,
    (controller) => controller.readEmbroideryFile(location, file.fileId),
  );

  /// Downloads [file] as it is stored, byte for byte: an alphabet, which has
  /// no stitches to download. Null as for [download].
  Future<Uint8List?> downloadStored(
    StorageLocation location,
    EmbroideryFile file,
  ) => _download(file, (controller) {
    var shown = -1;
    return controller.readStoredFile(
      location,
      file,
      progress: (read, total) {
        final percent = read * 100 ~/ total;
        if (percent == shown || !identical(_controller, controller)) return;
        shown = percent;
        state = state.copyWith(
          message: '${_l10n.downloadingFile(file.fileName)} $percent%',
        );
      },
    );
  });

  Future<T?> _download<T>(
    EmbroideryFile file,
    Future<T?> Function(MachineController controller) read,
  ) async {
    if (_blockedByApi) return null;
    if (_portHeld) return null;
    // Whatever is running clears the flag when it is done, not this.
    if (state.busy) return null;
    final controller = _controller;
    if (controller == null) return null;
    state = state.copyWith(
      busy: true,
      message: _l10n.downloadingFile(file.fileName),
    );
    downloadError = null;
    T? result;
    try {
      result = await read(controller);
      downloadError = controller.readFileError;
    } catch (error) {
      // The port went away in the middle of a command.
      downloadError = '$error';
    }
    // Not if it was disconnected meanwhile.
    if (identical(_controller, controller)) {
      state = state.copyWith(busy: false, message: _l10n.ready);
    }
    return result;
  }

  /// Downloads and parses a file into a viewable pattern.
  Future<EmbroideryPattern?> loadPattern(
    StorageLocation location,
    EmbroideryFile file,
  ) async {
    final downloaded = await download(location, file);
    final data = downloaded?.fileData;
    if (data == null) return null;
    return ExpFileParser.parseFromBytes(data, file.fileName);
  }

  /// Uploads an .EXP payload as a new file named [name].
  Future<CommandResult> upload(
    StorageLocation location,
    String name,
    Uint8List expBytes,
  ) async {
    if (_blockedByApi) return CommandResult.failure(_l10n.machineBusy);
    if (_portHeld) {
      return CommandResult.failure(
        _firmwareActive ? _l10n.firmwareBusy : _l10n.machineBusy,
      );
    }
    final controller = _controller;
    if (controller == null) {
      return CommandResult.failure(_l10n.notConnected);
    }

    final file = EmbroideryFile(
      fileName: name,
      fileData: expBytes,
      previewImageData: ExpFileParser.generatePreviewImage(expBytes),
    );
    state = state.copyWith(busy: true, message: _l10n.uploadingFile(name));
    final result = await controller.writeEmbroideryFile(file, location);
    if (result.success) {
      await refresh();
    } else {
      state = state.copyWith(busy: false, message: result.errorMessage);
    }
    return result;
  }

  /// Deletes a file, then refreshes listings.
  Future<bool> delete(StorageLocation location, EmbroideryFile file) async {
    if (_blockedByApi) return false;
    if (_portHeld) return false;
    if (state.busy) return false;
    final controller = _controller;
    if (controller == null) return false;
    state = state.copyWith(
      busy: true,
      message: _l10n.deletingFile(file.fileName),
    );
    final ok = await controller.deleteEmbroideryFile(location, file.fileId);
    if (ok) {
      await refresh();
    } else {
      state = state.copyWith(busy: false, message: _l10n.deleteFailed);
    }
    return ok;
  }

  /// Reads 32 (or 256 with [large]) bytes at [address] for the memory viewer.
  Future<CommandResult?> readMemory(int address, {bool large = false}) async {
    if (_blockedByApi) return CommandResult.failure(_l10n.machineBusy);
    if (_portHeld) {
      return CommandResult.failure(
        _firmwareActive ? _l10n.firmwareBusy : _l10n.machineBusy,
      );
    }
    final controller = _controller;
    if (controller == null) return null;
    _memoryOperations++;
    try {
      return await (large
          ? controller.engine.largeRead(address)
          : controller.engine.read(address));
    } finally {
      _memoryOperations--;
    }
  }

  /// Reads exactly [length] bytes at [address], or null on failure.
  Future<Uint8List?> readMemoryRange(int address, int length) async {
    if (_blockedByApi) return null;
    if (_portHeld) return null;
    final engine = _controller?.engine;
    if (engine == null || length <= 0) return null;
    _memoryOperations++;
    try {
      final result = await engine.readMemoryBlock(address, length);
      if (!result.success || result.binaryData == null) return null;
      return result.binaryData;
    } finally {
      _memoryOperations--;
    }
  }

  /// Returns the machine's checksum over [length] bytes at [address], or null
  /// on failure. Used for cheap change detection without transferring data.
  Future<int?> memorySum(int address, int length) async {
    if (_blockedByApi) return null;
    if (_portHeld) return null;
    final engine = _controller?.engine;
    if (engine == null || length <= 0) return null;
    _memoryOperations++;
    try {
      final result = await engine.sum(address, length);
      if (!result.success || result.response == null) return null;
      return int.tryParse(result.response!.trim(), radix: 16);
    } finally {
      _memoryOperations--;
    }
  }

  bool _dumpCancelled = false;
  void cancelDump() => _dumpCancelled = true;

  /// Reads memory from [start] up to (not including) [end] for a memory dump.
  ///
  /// [target] selects which processor to read: the sewing machine, or the
  /// embroidery module (which requires opening its serial session first).
  ///
  /// On a read error the block is retried up to [maxRetries] times, pausing
  /// [retryDelay] between attempts. If the read still fails (or the dump is
  /// cancelled) the bytes collected so far are returned so the caller can save
  /// a partial file and resume it later. Returns null only when there is no
  /// engine, the range is empty, or nothing at all was read.
  Future<Uint8List?> dumpMemory({
    required int start,
    required int end,
    SessionMode target = SessionMode.sewingMachine,
    void Function(int done, int total)? progress,
    int maxRetries = 10,
    Duration retryDelay = const Duration(seconds: 3),
  }) async {
    if (_blockedByApi) return null;
    if (_portHeld) return null;
    final controller = _controller;
    final engine = controller?.engine;
    if (controller == null || engine == null || end <= start) return null;
    _dumpCancelled = false;
    state = state.copyWith(busy: true, message: _l10n.dumpingMemory);

    // Suppress per-block traffic logging so a large dump doesn't flood the
    // debug views with data or slow the transfer down. Counters still update.
    final log = ref.read(trafficLogProvider);
    final wasRecording = log.recordEvents;
    log.recordEvents = false;

    var moduleSession = false;
    final builder = BytesBuilder();
    final total = end - start;
    var addr = start;
    try {
      // Point the serial session at the requested processor before reading.
      if (target == SessionMode.embroideryModule) {
        final mode = await controller.getCurrentSessionMode();
        if (mode == SessionMode.sewingMachine) {
          final started = await engine.sessionStart();
          if (!started.success) {
            state = state.copyWith(message: _l10n.moduleUnavailable);
            return null;
          }
        } else if (mode == null) {
          state = state.copyWith(message: _l10n.moduleUnavailable);
          return null;
        }
        moduleSession = true;
        await engine.protocolReset();
      } else {
        await engine.sessionEnd();
        await engine.protocolReset();
      }

      while (addr < end) {
        if (_dumpCancelled) break;
        final remaining = end - addr;
        final chunk = remaining >= 256 ? 256 : remaining;

        CommandResult? result;
        for (var attempt = 0; attempt <= maxRetries; attempt++) {
          if (_dumpCancelled) break;
          result = await engine.readMemoryBlock(addr, chunk);
          if (result.success && result.binaryData != null) break;
          if (attempt == maxRetries) break;
          final addrHex = addr.toRadixString(16).toUpperCase().padLeft(6, '0');
          state = state.copyWith(
            message: _l10n.retryingRead(addrHex, attempt + 1, maxRetries),
          );
          await Future.delayed(retryDelay);
        }

        if (_dumpCancelled) break;
        if (result == null || !result.success || result.binaryData == null) {
          break; // Retries exhausted; return what we have for resuming.
        }
        builder.add(result.binaryData!);
        addr += chunk;
        progress?.call(addr - start, total);
      }
      state = state.copyWith(message: _l10n.ready);
      return builder.toBytes();
    } finally {
      if (moduleSession) await engine.sessionEnd();
      log.recordEvents = wasRecording;
      state = state.copyWith(busy: false);
    }
  }

  void cancelFirmware() => _firmwareCancelled = true;

  Future<CommandResult> runFirmware({
    FirmwareImage? image,
    List<FirmwareCandidate>? candidates,
    required SessionMode target,
    required FirmwareOperation operation,
    FirmwareProgress? progress,
  }) async {
    final engine = _controller?.engine;
    if (engine == null || !state.isConnected) {
      return CommandResult.failure(_l10n.connectFirst);
    }
    if (state.busy || _portHeld) {
      return CommandResult.failure(_l10n.machineBusy);
    }
    final matching =
        operation == FirmwareOperation.verify && candidates != null;
    if (candidates != null &&
        (!matching ||
            candidates.isEmpty ||
            candidates.any((candidate) => candidate.image.target != target))) {
      return CommandResult.failure(_l10n.selectFirmwareCandidates);
    }
    if (operation != FirmwareOperation.download && !matching && image == null) {
      return CommandResult.failure(_l10n.selectFirmwareFirst);
    }
    if (operation != FirmwareOperation.download &&
        !matching &&
        image?.target != target) {
      return CommandResult.failure(_l10n.firmwareTargetMismatch);
    }
    _firmwareActive = true;
    _firmwareCancelled = false;
    state = state.copyWith(
      busy: true,
      message: _l10n.firmwareOperationProgress(operation.name),
    );
    final transfer = FirmwareTransfer(engine, localizations: _l10n);
    final log = ref.read(trafficLogProvider);
    final wasRecording = log.recordEvents;
    log.recordEvents = false;
    var result = CommandResult.failure(_l10n.firmwareIncomplete);
    final rate = state.baudRate;
    final tooSlow =
        operation == FirmwareOperation.download &&
        target == SessionMode.embroideryModule &&
        rate != null &&
        rate < _modulePageBaud;
    try {
      if (tooSlow && !await _moveFirmwareTo(engine, _modulePageBaud)) {
        result = CommandResult.failure(
          _l10n.modulePagesNeedBaud('$_modulePageBaud'),
        );
      } else {
        result = await transfer.run(
          image: image,
          candidates: candidates,
          target: target,
          operation: operation,
          fastModuleSession: (state.baudRate ?? 0) > 19200,
          progress: progress,
          cancelled: () => _firmwareCancelled,
        );
      }
    } catch (error) {
      result = CommandResult.failure(_l10n.firmwareOperationError('$error'));
    } finally {
      if (tooSlow && state.baudRate != rate) {
        // What was read is good either way. If the machine will not go back,
        // the link stays up at the faster rate.
        try {
          await _moveFirmwareTo(engine, rate);
        } catch (_) {
          // The port has gone; the next command will say so.
        }
      }
      if (transfer.requiresPowerCycle) {
        try {
          await _teardown(propagateErrors: true);
        } catch (error) {
          result = CommandResult.failure(
            _l10n.closeConnectionError(
              '${result.errorMessage ?? result.response}',
              '$error',
            ),
          );
        }
        final message = _l10n.powerCycleRequired(
          result.errorMessage ?? _l10n.firmwareUploaded,
        );
        result = result.success
            ? CommandResult.ok(response: message)
            : CommandResult.failure(message);
        state = MachineSessionState(message: message);
      } else {
        state = state.copyWith(
          busy: false,
          message: result.errorMessage ?? result.response,
        );
      }
      log.recordEvents = wasRecording;
      _firmwareActive = false;
    }
    return result;
  }

  /// The serial port to burn firmware over: that of the connection, or the one
  /// last chosen if there is none, because a machine whose application is
  /// damaged cannot be connected to. Null over a relay.
  String? get burnPort =>
      state.isConnected ? _port : ref.read(selectedPortProvider);

  /// Burns the application flash with what [fetch] returns, through the boot
  /// ROM. Throws [BurnException] if it fails.
  ///
  /// The connection is given up for it, since the machine has to be switched
  /// off and on, and is not made again.
  Future<void> burnApplication(
    FirmwareFetcher fetch, {
    bool resume = false,
    void Function(BurnStage stage)? onStage,
    void Function(int done, int total)? onProgress,
    bool Function()? cancelled,
  }) async {
    final name = burnPort;
    if (name == null) throw const BurnException(BurnFailure.port);
    if (state.busy ||
        state.isConnecting ||
        _apiActive ||
        _memoryOperations > 0 ||
        _portHeld) {
      throw StateError('The machine is not free');
    }
    // For another burn, or connecting again, once the connection has gone.
    ref.read(selectedPortProvider.notifier).select(name);
    _firmwareActive = true;
    state = state.copyWith(busy: true, message: _l10n.burnTitle);
    final log = ref.read(trafficLogProvider);
    final wasRecording = log.recordEvents;
    log.recordEvents = false;
    try {
      // The boot ROM is asked again before anything is written. Asking here
      // first spares the download and the switching off and on.
      onStage?.call(BurnStage.checking);
      final info = await _controller?.readFirmwareInfo();
      if (info != null &&
          info.mode == SessionMode.sewingMachine &&
          !ApplicationBurner.accepts(info.version)) {
        throw BurnException(BurnFailure.incompatible, info.version);
      }
      onStage?.call(BurnStage.downloading);
      final image = await fetch(onProgress: onProgress, cancelled: cancelled);
      if (cancelled?.call() ?? false) {
        throw const BurnException(BurnFailure.cancelled);
      }
      await _teardown();
      state = MachineSessionState(busy: true, message: _l10n.burnTitle);
      final port = ref.read(transportFactoryProvider)(
        name,
        baudRate: ApplicationBurner.bootRate,
      );
      try {
        await port.open();
      } catch (error) {
        throw BurnException(BurnFailure.port, '$error');
      }
      final burner = ApplicationBurner(port);
      try {
        await burner.burn(
          image,
          resume: resume,
          onStage: onStage,
          onProgress: onProgress,
          cancelled: cancelled,
        );
      } finally {
        await burner.dispose();
        await port.close();
      }
    } finally {
      log.recordEvents = wasRecording;
      _firmwareActive = false;
      if (ref.mounted) {
        state = state.copyWith(
          busy: false,
          message: state.isConnected ? _l10n.ready : _l10n.disconnected,
        );
      }
    }
  }

  /// Whether designs can be sewn over this connection. The relay passes on
  /// commands of the old protocol and nothing else.
  bool get canSew => state.isConnected && _controller?.engine is SerialProtocolEngine;

  /// Whether the settings of the machine's setup menu can be read and set:
  /// an Artista sewing machine (NMMV firmware, which keeps them in its flash
  /// where [UpperTension], [MotorSpeed] and [GeneralSettings] say) on a
  /// direct serial connection, with nothing else going on. Writing them takes
  /// the `Z` command, which the relay does not pass.
  bool get canChangeSettings =>
      canSew &&
      !state.busy &&
      !_portHeld &&
      !_apiActive &&
      (state.sewing?.version.startsWith('NMMV') ?? false);

  /// Reads the upper thread tension of the machine's setup menu, 0 to 16.
  /// Null if it cannot be read.
  Future<int?> readUpperTension() => _withSewingMachine((engine) async {
    final result = await engine.readByte(UpperTension.address);
    final data = result.binaryData;
    if (!result.success || data == null || data.length != 1) return null;
    return UpperTension.fromByte(data.single);
  });

  /// Sets the upper thread tension of the machine's setup menu to [value],
  /// 0 to 16, as its own screen does: in flash, where it stays when the
  /// machine is switched off. The byte is read back to make sure. A value it
  /// has already is not written again.
  Future<bool> writeUpperTension(int value) async {
    if (value < 0 || value > UpperTension.max) return false;
    return await _withSewingMachine((engine) async {
          final before = await engine.readByte(UpperTension.address);
          if (!before.success || before.binaryData?.length != 1) return false;
          if (before.binaryData!.single != value) {
            final written = await engine.flashByte(UpperTension.address, value);
            if (!written.success) return false;
          }
          final after = await engine.readByte(UpperTension.address);
          return after.success &&
              after.binaryData?.length == 1 &&
              after.binaryData!.single == value;
        }) ??
        false;
  }

  /// Reads [length] bytes, 32 at most, of the sewing machine's memory from
  /// [address]. Null if they cannot be read.
  Future<Uint8List?> readMachineSettings(int address, int length) {
    assert(length > 0 && length <= 32);
    return _withSewingMachine(
      (engine) => _readSettings(engine, address, length),
    );
  }

  /// Programs settings into the sewing machine's flash, one byte at a time
  /// and in the order given, as `(address, byte)`. A byte that already has
  /// its value is not written again, and afterwards they are all read back
  /// to make sure. Only the bytes of [UpperTension], [MotorSpeed] and
  /// [GeneralSettings] may be written, and those of [HoopGuard] and
  /// [SewingLimits] within their bounds if the machine's firmware has them;
  /// anything else is refused
  /// before anything is sent.
  Future<bool> writeMachineSettings(List<(int, int)> writes) async {
    if (writes.isEmpty) return true;
    final addresses = [for (final (a, _) in writes) a];
    final first = addresses.reduce((a, b) => a < b ? a : b);
    final length = addresses.reduce((a, b) => a > b ? a : b) - first + 1;
    if (length > 32 ||
        !addresses.every(_isSetting) ||
        writes.any((w) => w.$2 < 0 || w.$2 > 0xFF) ||
        writes.any((w) => _isHoopGuard(w.$1) && w.$2 > HoopGuard.most) ||
        (addresses.any(_isHoopGuard) && !hasHoopGuard) ||
        writes.any((w) => _isLimit(w.$1) && !SewingLimits.allows(w.$1, w.$2)) ||
        (addresses.any(_isLimit) && !hasSewingLimits)) {
      return false;
    }
    return await _withSewingMachine((engine) async {
          final before = await _readSettings(engine, first, length);
          if (before == null) return false;
          for (final (address, value) in writes) {
            if (before[address - first] == value) continue;
            final written = await engine.flashByte(address, value);
            if (!written.success) return false;
          }
          final after = await _readSettings(engine, first, length);
          return after != null &&
              writes.every((w) => after[w.$1 - first] == w.$2);
        }) ??
        false;
  }

  /// The bytes [writeMachineSettings] may write. The first pair of the
  /// beeper's, which its screen does not show, is not among them.
  /// Whether the sewing machine's firmware has [HoopGuard]'s guard times.
  bool get hasHoopGuard => HoopGuard.supportedBy(state.sewing?.version ?? '');

  /// Whether the sewing machine's firmware has [SewingLimits].
  bool get hasSewingLimits =>
      SewingLimits.supportedBy(state.sewing?.version ?? '');

  static bool _isLimit(int address) =>
      address == SewingLimits.capAddress ||
      address == SewingLimits.fullSpeedAddress;

  static bool _isHoopGuard(int address) =>
      address == HoopGuard.beforeAddress || address == HoopGuard.afterAddress;

  static bool _isSetting(int address) =>
      _isHoopGuard(address) ||
      _isLimit(address) ||
      address == UpperTension.address ||
      address == MotorSpeed.address ||
      address == MotorSpeed.address + 1 ||
      (address >= GeneralSettings.address &&
          address < GeneralSettings.address + 2) ||
      (address >= GeneralSettings.address + 4 &&
          address < GeneralSettings.address + GeneralSettings.length);

  static Future<Uint8List?> _readSettings(
    SerialProtocolEngine engine,
    int address,
    int length,
  ) async {
    final result = await engine.read(address);
    final data = result.binaryData;
    if (!result.success || data == null || data.length < length) return null;
    return Uint8List.fromList(data.sublist(0, length));
  }

  /// Runs [body] with the link pointed at the sewing machine rather than the
  /// embroidery module, and the machine marked busy meanwhile. Nothing is
  /// done unless [canChangeSettings], or unless the marker at 0x57FF80 says the
  /// sewing machine is answering: a byte written into the module's flash
  /// instead would be a byte in the wrong place.
  Future<T?> _withSewingMachine<T>(
    Future<T?> Function(SerialProtocolEngine engine) body,
  ) async {
    final controller = _controller;
    final engine = controller?.engine;
    if (!canChangeSettings ||
        controller == null ||
        engine is! SerialProtocolEngine) {
      return null;
    }
    _memoryOperations++;
    state = state.copyWith(busy: true);
    try {
      await engine.sessionEnd();
      if (await controller.getCurrentSessionMode() !=
          SessionMode.sewingMachine) {
        return null;
      }
      return await body(engine);
    } finally {
      _memoryOperations--;
      if (ref.mounted) state = state.copyWith(busy: false);
    }
  }

  /// Sews [design] with the xystitch protocol. See [sewDesign] for the
  /// arguments and the result; throws [XystitchException] if it fails.
  Future<bool> sew(
    SewingDesign design, {
    void Function(SewingProgress progress)? onProgress,
    void Function(String text)? onWaiting,
    JobControl control = const JobControl(),
    bool startPaused = false,
  }) async {
    final controller = _controller;
    final engine = controller?.engine;
    if (!canSew || state.busy || _portHeld || engine is! SerialProtocolEngine) {
      throw StateError('The machine is not free');
    }
    final rate = state.baudRate;
    _sewing = true;
    state = state.copyWith(busy: true, message: _l10n.remoteSewing);
    try {
      if (!await _settle(engine) || !await _moveTo(engine, _sewingBaud)) {
        throw const XystitchException(XystitchFailure.lost);
      }
      return await engine.withRawPort((port) async {
        final link = XystitchLink(
          port,
          timing: ref.read(xystitchTimingProvider),
          onWaiting: onWaiting,
        );
        try {
          return await sewDesign(
            link,
            design,
            onProgress: onProgress,
            control: control,
            startPaused: startPaused,
          );
        } finally {
          await link.dispose();
        }
      });
    } finally {
      if (identical(_controller, controller)) {
        await _recoverFromSewing(engine, rate);
      }
      _sewing = false;
      if (ref.mounted && identical(_controller, controller)) {
        state = state.copyWith(busy: false, message: _l10n.ready);
      }
    }
  }

  /// Leaves the old protocol idle and talking to the sewing machine, which is
  /// where `start` is recognised.
  ///
  /// The machine's first echo after it has let go of the module is a slow one,
  /// and the reset can trip over its own repeated probe; another reset without
  /// that in front of it puts things right.
  Future<bool> _settle(SerialProtocolEngine engine) async {
    await engine.sessionEnd();
    for (var attempt = 0; attempt < 4; attempt++) {
      if ((await engine.protocolReset()).success) return true;
    }
    return false;
  }

  /// Back to the old protocol at [rate]. After a job that was broken off the
  /// machine keeps the port for up to 15 seconds while it tidies up.
  Future<void> _recoverFromSewing(SerialProtocolEngine engine, int? rate) async {
    final clock = Stopwatch()..start();
    try {
      do {
        if ((await engine.protocolReset()).success) {
          if (rate == null || await _moveTo(engine, rate)) return;
        }
      } while (clock.elapsed < ref.read(xystitchTimingProvider).busyLimit);
    } catch (_) {
      // The port has gone; the next command will say so.
    }
  }

  Future<bool> _moveTo(SerialProtocolEngine engine, int baud) async {
    if (state.baudRate == baud) return true;
    final moved = await engine.changeBaudRate(baud, revertTo: state.baudRate);
    if (!moved.success) return false;
    if (ref.mounted) state = state.copyWith(baudRate: baud);
    // The handshake at the new rate leaves the module on the line.
    return _settle(engine);
  }

  /// [_moveTo] for either kind of connection.
  Future<bool> _moveFirmwareTo(ProtocolEngine engine, int baud) async {
    if (engine is SerialProtocolEngine) return _moveTo(engine, baud);
    if (engine is! RelayEngine || !engine.supportsBaudChange) return false;
    if (!(await engine.changeBaudRate(baud)).success) return false;
    state = state.copyWith(baudRate: baud);
    return true;
  }

  /// Disconnects and releases resources.
  Future<void> disconnect() async {
    if (_blockedByApi) return;
    if (_firmwareActive) {
      state = state.copyWith(message: _l10n.cancelFirmwareBeforeDisconnect);
      return;
    }
    if (_sewing) {
      state = state.copyWith(message: _l10n.machineBusy);
      return;
    }
    await _teardown();
    state = MachineSessionState(message: _l10n.disconnected);
  }

  Future<void> _teardown({bool propagateErrors = false}) async {
    final cleanup = _cleanup;
    _controller = null;
    _cleanup = null;
    _port = null;
    try {
      await cleanup?.call();
    } catch (_) {
      if (propagateErrors) rethrow;
    }
  }
}
