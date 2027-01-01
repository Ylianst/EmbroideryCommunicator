import 'dart:convert';
import 'dart:typed_data';

import '../domain/models/embroidery_file.dart';
import '../domain/models/enums.dart';
import '../domain/models/firmware_info.dart';
import 'command_result.dart';
import 'design_cipher.dart';
import 'protocol_engine.dart';
import 'session_mode_register.dart';

/// Delays and retry counts for high-level machine operations.
///
/// Defaults mirror the legacy C# app; [ControllerTiming.fast] removes the long
/// waits for tests driving a synchronous fake machine.
class ControllerTiming {
  final Duration functionRetryDelay;
  final int functionMaxRetries;
  final Duration deleteDelay;
  final Duration storeDelay;

  const ControllerTiming({
    this.functionRetryDelay = const Duration(milliseconds: 100),
    this.functionMaxRetries = 5,
    this.deleteDelay = const Duration(seconds: 6),
    this.storeDelay = const Duration(seconds: 5),
  });

  static const ControllerTiming fast = ControllerTiming(
    functionRetryDelay: Duration.zero,
    functionMaxRetries: 5,
    deleteDelay: Duration.zero,
    storeDelay: Duration.zero,
  );
}

/// Where a module firmware generation keeps what the high-level flows read
/// and write, and which of the machine functions it has.
///
/// The function register (`0xFFFED0`), the identity block and the card-status
/// byte are in the same place in every generation; everything else moved
/// between 1.xx and 2.xx.
class ModuleLayout {
  /// Argument 1 -- the 1-based file number.
  final int arg1;

  /// Argument 2 -- the page number / flag. Null where the firmware takes the
  /// page from the page functions alone and there is nothing to write.
  final int? arg2;

  final int fileCount;
  final int attributes;
  final int names;
  final int previewBase;
  final int fileLengths;
  final int fileData;
  final int writeMain;
  final int writePreview;
  final int blockSize;

  /// Whether 'Select module memory' (0x00A1) and 'Select PC Card' (0x0051)
  /// exist. Without them the functions act on the PC card and nothing else.
  final bool hasStorageSelect;

  /// Directory pages of 27 files the firmware can show: 'Move to page 3'
  /// (0x00C1) came later than the first two.
  final int pages;

  /// Whether uploading, deleting and formatting are driven on this firmware.
  final bool writable;

  const ModuleLayout({
    required this.arg1,
    required this.arg2,
    required this.fileCount,
    required this.attributes,
    required this.names,
    required this.previewBase,
    required this.fileLengths,
    required this.fileData,
    required this.writeMain,
    required this.writePreview,
    required this.blockSize,
    required this.hasStorageSelect,
    required this.pages,
    required this.writable,
  });

  /// Module firmware 2.xx and later (in use on 2.08 and 3.01).
  static const ModuleLayout v2 = ModuleLayout(
    arg1: 0x0201DC,
    arg2: 0x0201E1,
    fileCount: 0x024080,
    attributes: 0x0240B9,
    names: 0x0240D5,
    previewBase: 0x02452E,
    fileLengths: 0x028F40,
    fileData: 0x028F48,
    writeMain: 0x028E98,
    writePreview: 0x024480,
    blockSize: 0x02409D,
    hasStorageSelect: true,
    pages: 3,
    writable: true,
  );

  /// Module firmware 1.xx, read out of SRMV01.48 (February 1998).
  ///
  /// The same tables as later firmware, lower in memory: the directory block
  /// by 0x80 and the file-transfer block by 0xD0. The function handler
  /// (H'2058EC) knows 0x08, 0x10, 0x20, 0x30, 0x40, 0x60 and 0x80 only -- no
  /// storage selection and no third page -- and refuses every one of them
  /// unless a card is in, so what it lists is the PC card. It keeps the page
  /// itself (set by 0x0031 / 0x0061), so there is no second argument.
  ///
  /// Reading is all that is driven here. The upload and delete functions are
  /// there in the firmware, but their block layouts have not been checked
  /// against it, and a wrong one would be written to the user's card.
  static const ModuleLayout v1 = ModuleLayout(
    arg1: 0x020152,
    arg2: null,
    fileCount: 0x024000,
    attributes: 0x024039,
    names: 0x024055,
    previewBase: 0x0244AE,
    fileLengths: 0x028E70,
    fileData: 0x028E78,
    writeMain: 0x028DC8,
    writePreview: 0x024400,
    blockSize: 0x02401D,
    hasStorageSelect: false,
    pages: 2,
    writable: false,
  );

  /// The layout for a module whose firmware banner parsed to [versionCode]
  /// (BCD-hex, `0` when unknown -- which is treated as current firmware).
  static ModuleLayout forVersion(int versionCode) =>
      (versionCode != 0 && versionCode < 0x0200) ? v1 : v2;
}

/// Pair of firmware infos returned by [MachineController.readAllFirmwareInfo].
class FirmwareInfoPair {
  final FirmwareInfo? sewingMachine;
  final FirmwareInfo? embroideryModule;

  /// There is a module, but the sewing machine has put it away: see
  /// [MachineController._modulePutAway].
  final bool modulePutAway;
  const FirmwareInfoPair(this.sewingMachine, this.embroideryModule,
      {this.modulePutAway = false});
}

/// High-level operations for the Bernina embroidery machine.
///
/// Ported from the high-level methods of the legacy `SerialStack.cs`. It builds
/// on [SerialProtocolEngine] to list files, read previews, download/upload/delete
/// embroidery files, and read firmware information.
class MachineController {
  MachineController(this.engine, {this.timing = const ControllerTiming()});

  final ProtocolEngine engine;
  final ControllerTiming timing;

  // Preview caches (mirrors the legacy client-side caching).
  final Map<String, Uint8List> previewCache = {};
  final Map<String, Uint8List> previewCacheFastLookup = {};

  bool _busy = false;
  bool get isBusy => _busy;

  /// Why the last [readEmbroideryFile] returned null: the step it got to and
  /// what went wrong there, in English, for reports. Null if it succeeded.
  String? readFileError;

  /// Cached embroidery-module firmware version (BCD-hex, `0` = unknown). Drives
  /// the firmware >= 3.09 extra-data gate (see SerialProtocol/DllAnalysis.md ┬º5.1).
  int moduleVersionCode = 0;
  bool get _hasExtraDataBlock => moduleVersionCode >= 0x0309;

  /// A confirmed pre-2.10 (v2) module takes the legacy subset path: it fails the
  /// firmware >= 2.10 capability gate and has no extra-data-block concept at all
  /// (SerialProtocol/DllAnalysis.md ┬º5.2, Gate A). Unknown version (`0`) is
  /// treated as capable so a failed version read never drops file data.
  bool get _isLegacyV2Module =>
      moduleVersionCode != 0 && moduleVersionCode < 0x0210;

  /// Addresses and functions for the attached module's firmware generation.
  ModuleLayout get layout => ModuleLayout.forVersion(moduleVersionCode);

  // Well-known machine addresses.
  static const int _addrFirmware = 0x200100;
  static const int _addrPcCard = 0xFFFED9;
  static const int _addrModuleState = 0x114D78; // in the sewing machine
  static const int _addrFunction = 0xFFFED0;
  static const int _previewSize = 0x22E; // 558 bytes
  // Everything else the flows touch is in [layout]: it moved between
  // firmware generations.

  static const int _funcSelectModule = 0x00A1; // 'Select module memory'
  static const int _funcSelectPcCard = 0x0051; // 'Select PC Card'
  static const int _funcCleanup = 0x0101; // 'End session'

  // ---------------------------------------------------------------------------
  // Low-level building blocks (unguarded)
  // ---------------------------------------------------------------------------

  /// Sets argument 1 (the 1-based file number) for a subsequent function
  /// invocation. See SerialProtocol/MachineFunctions.md.
  Future<CommandResult> setArgument1(int value) =>
      engine.write(layout.arg1, Uint8List.fromList([value & 0xFF]));

  /// Sets argument 2 (the page number / flag) for a subsequent function
  /// invocation. Firmware 1.xx has no such byte -- it keeps the page itself --
  /// so there this writes nothing and succeeds.
  Future<CommandResult> setArgument2(int value) {
    final address = layout.arg2;
    if (address == null) {
      return Future.value(CommandResult.ok(response: 'No argument 2'));
    }
    return engine.write(address, Uint8List.fromList([value & 0xFF]));
  }

  /// Invokes a machine function by writing [functionId] to 0xFFFED0 and polling
  /// 0xFFFED0 until the first two bytes read back 0x0002 or 0x0000. Function
  /// codes and names are catalogued in SerialProtocol/MachineFunctions.md.
  Future<CommandResult> invokeFunction(int functionId,
      {Duration delay = Duration.zero}) async {
    final bytes = Uint8List.fromList([(functionId >> 8) & 0xFF, functionId & 0xFF]);
    final writeResult = await engine.write(_addrFunction, bytes);
    if (!writeResult.success) {
      return CommandResult.failure(
          'Failed to write function ID: ${writeResult.errorMessage}');
    }

    for (var attempt = 0; attempt <= timing.functionMaxRetries; attempt++) {
      if (delay > Duration.zero) await Future.delayed(delay);

      final readResult = await engine.read(_addrFunction);
      if (!readResult.success) {
        return CommandResult.failure(
            'Failed to read function status: ${readResult.errorMessage}');
      }
      final data = readResult.binaryData;
      if (data == null || data.length < 2) {
        return CommandResult.failure('Invalid function status response');
      }

      final value = (data[0] << 8) | data[1];
      if (value == 0x0002 || value == 0x0000) {
        return CommandResult.ok(
            response: 'Function 0x${functionId.toRadixString(16)} ok',
            binaryData: data);
      }
      if (attempt < timing.functionMaxRetries) {
        await Future.delayed(timing.functionRetryDelay);
      } else {
        return CommandResult.failure(
            'Function 0x${functionId.toRadixString(16)} failed, '
            'got 0x${value.toRadixString(16)}');
      }
    }
    return CommandResult.failure('Function invocation failed');
  }

  /// Reads the current session mode from 0x57FF80 (0xB4A5 => sewing machine).
  Future<SessionMode?> getCurrentSessionMode() async {
    await engine.protocolReset();
    final result = await engine.read(SessionModeRegister.address);
    final data = result.binaryData;
    if (!result.success ||
        data == null ||
        data.length < SessionModeRegister.byteLength) {
      return null;
    }
    if (SessionModeRegister.isSewingMachine(data)) {
      return SessionMode.sewingMachine;
    }
    return SessionMode.embroideryModule;
  }

  /// Reads firmware info from 0x200100 for the current mode.
  Future<FirmwareInfo?> readFirmwareInfo() async {
    final mode = await getCurrentSessionMode();
    if (mode == null) return null;
    final isSewing = mode == SessionMode.sewingMachine;

    final data = await _readFirmwareIdentity();
    if (data == null) return null;

    var index = 0;
    final version = _readNullString(data, index);
    index = version.next;
    String? language;
    if (isSewing) {
      final lang = _readNullString(data, index);
      language = lang.value;
      index = lang.next;
    }
    final manufacturer = _readNullString(data, index);
    index = manufacturer.next;
    final date = _readNullString(data, index);

    var pcCardInserted = false;
    if (!isSewing) {
      final pc = await engine.read(_addrPcCard);
      if (pc.success && pc.binaryData != null && pc.binaryData!.isNotEmpty) {
        pcCardInserted = (pc.binaryData![0] & 0x01) == 0x01;
      }
    }

    final versionCode = FirmwareInfo.parseVersionCode(version.value);
    if (!isSewing) moduleVersionCode = versionCode;

    return FirmwareInfo(
      mode: mode,
      version: version.value,
      versionCode: versionCode,
      language: language,
      manufacturer: manufacturer.value,
      date: date.value,
      pcCardInserted: pcCardInserted,
    );
  }

  /// Reads and caches the embroidery module's firmware version code so the
  /// firmware >= 3.09 extra-data gate can be evaluated. Must be called while in
  /// embroidery mode; a no-op once the version is known.
  Future<void> _ensureModuleVersion() async {
    if (moduleVersionCode != 0) return;
    final result = await engine.read(_addrFirmware);
    final data = result.binaryData;
    if (!result.success || data == null) return;
    moduleVersionCode = FirmwareInfo.parseVersionCode(_readNullString(data, 0).value);
  }

  // ---------------------------------------------------------------------------
  // Top-level operations (guarded by the busy flag)
  // ---------------------------------------------------------------------------

  /// Reads firmware from both the sewing machine and embroidery module.
  Future<FirmwareInfoPair?> readAllFirmwareInfo() async {
    return _guarded(() async {
      await engine.sessionEnd();
      await engine.protocolReset();

      final sewing = await readFirmwareInfo();
      if (sewing == null) return null;

      final start = await engine.sessionStart();
      if (!start.success) {
        return FirmwareInfoPair(sewing, null,
            modulePutAway: await _modulePutAway(sewing));
      }

      await engine.protocolReset();
      final module = await readFirmwareInfo();
      if (module == null) {
        await engine.sessionEnd();
        return FirmwareInfoPair(sewing, null);
      }

      await engine.sessionEnd();
      return FirmwareInfoPair(sewing, module);
    });
  }

  /// Whether the sewing machine has a module, but is showing its sewing screens.
  ///
  /// It takes the module off line when one of the keys for those is pressed, and
  /// then does not answer 'TrMEYQ' until the embroidery key is pressed. Its
  /// firmware has always done so. 0x114D78 is where it keeps how far it has got
  /// with the module, and 0xEE is for one that was there and has been put away.
  /// That was read out of V3.01, which V5 is made from; in others it may be
  /// elsewhere, so they are not asked.
  Future<bool> _modulePutAway(FirmwareInfo sewing) async {
    final code = sewing.versionCode;
    if (!sewing.version.startsWith('NMMV') ||
        (code != 0x0301 && code >> 8 != 0x05)) {
      return false;
    }
    await engine.protocolReset();
    final result = await engine.read(_addrModuleState & ~0x1F);
    final data = result.binaryData;
    return result.success &&
        data != null &&
        data.length == 32 &&
        data[_addrModuleState & 0x1F] == 0xEE;
  }

  /// Whether a PC card is in the embroidery module's slot right now, or null
  /// if the machine could not be asked.
  Future<bool?> readPcCardInserted() {
    return _guarded(() async {
      if (!await _enterEmbroideryMode()) return null;
      try {
        await engine.protocolReset();
        return await _readPcCardInserted();
      } finally {
        await engine.sessionEnd();
      }
    });
  }

  /// Lists embroidery files at [location] (module memory or PC card).
  Future<List<EmbroideryFile>?> readEmbroideryFiles(
    StorageLocation location, {
    bool loadPreviews = false,
    void Function(int current, int total)? progress,
    void Function(EmbroideryFile)? onFileLoaded,
    bool useFastCacheLookup = false,
    bool closeSession = true,
  }) {
    return _guarded(() async {
      var sessionStarted = false;
      List<EmbroideryFile>? files;
      try {
        if (!await _enterEmbroideryMode()) return null;
        sessionStarted = true;

        // Firmware without storage selection lists the PC card and has no
        // way to be asked for anything else.
        if (!_canReach(location)) return <EmbroideryFile>[];

        if (location == StorageLocation.pcCard) {
          await engine.protocolReset();
          if (!await _pcCardPresent()) return null;
        }

        if (!await _selectStorage(location)) return null;

        // Initialize reading.
        if (!(await setArgument1(0x01)).success) return null;
        if (!(await setArgument2(0x00)).success) return null;
        if (!(await invokeFunction(0x0031)).success) return null; // Move to page 1
        if (!(await invokeFunction(0x0021)).success) return null; // Load directory

        final countResult = await engine.read(layout.fileCount);
        if (!countResult.success ||
            countResult.binaryData == null ||
            countResult.binaryData!.isEmpty) {
          return null;
        }
        final totalFileCount = countResult.binaryData![0];
        files = <EmbroideryFile>[];

        if (!(await setArgument2(0)).success) return null;

        var fileIndex = 0;
        var pageIndex = 0;
        while (fileIndex < totalFileCount) {
          final filesOnPage =
              (totalFileCount - fileIndex) < 27 ? totalFileCount - fileIndex : 27;

          final attrs = await engine.read(layout.attributes);
          if (!attrs.success || attrs.binaryData == null) return null;

          final names = await engine.readMemoryBlockChecked(
              layout.names, filesOnPage * 32);
          if (!names.success || names.binaryData == null) return null;

          // Surface the names/attributes for the whole page first, then fill in
          // the previews so thumbnails stream in without holding back the names.
          final pageStart = fileIndex;
          final pageFiles = <EmbroideryFile>[];
          for (var i = 0; i < filesOnPage; i++) {
            final file = EmbroideryFile(
              fileId: pageStart + i,
              fileAttributes: attrs.binaryData![i],
              fileName: _extractName(names.binaryData!, i * 32),
            );
            if (file.fileName.isEmpty) file.fileName = '${file.fileId}';
            files.add(file);
            pageFiles.add(file);
            onFileLoaded?.call(file);
          }
          fileIndex += filesOnPage;

          if (loadPreviews) {
            for (var i = 0; i < pageFiles.length; i++) {
              await _loadPreview(pageFiles[i], i, useFastCacheLookup);
              progress?.call(pageStart + i + 1, totalFileCount);
              onFileLoaded?.call(pageFiles[i]);
            }
          } else {
            progress?.call(fileIndex, totalFileCount);
          }

          if (fileIndex < totalFileCount) {
            pageIndex++;
            if (pageIndex >= layout.pages) break; // no function for more
            if (!(await setArgument2(pageIndex)).success) return null;
            if (pageIndex == 1 && !(await invokeFunction(0x0061)).success) { // Move to page 2
              return null;
            } else if (pageIndex == 2 &&
                !(await invokeFunction(0x00C1)).success) { // Move to page 3
              return null;
            }
          }
        }
        return files;
      } finally {
        if (sessionStarted) {
          await invokeFunction(_funcCleanup);
          if (closeSession) await engine.sessionEnd();
        }
      }
    });
  }

  /// Reads the 558-byte preview bitmap for [fileId] at [location].
  Future<Uint8List?> readEmbroideryFilePreview(
      StorageLocation location, int fileId) {
    return _guarded(() async {
      var sessionStarted = false;
      try {
        if (!await _enterEmbroideryMode()) return null;
        sessionStarted = true;

        if (!_canReach(location)) return null;
        if (location == StorageLocation.pcCard && !await _pcCardPresent()) {
          return null;
        }
        if (!await _selectStorage(location)) return null;

        if (!(await setArgument1(fileId + 1)).success) return null;
        if (!(await setArgument2(0x00)).success) return null;
        // 0x0031 = 'Move to page 1', 0x0061 = 'Move to page 2'
        final initFunc = fileId < 27 ? 0x0031 : 0x0061;
        if (!(await invokeFunction(initFunc)).success) return null;
        if (!(await invokeFunction(0x0021)).success) return null; // Load directory

        final countResult = await engine.read(layout.fileCount);
        if (!countResult.success ||
            countResult.binaryData == null ||
            countResult.binaryData!.isEmpty) {
          return null;
        }
        final total = countResult.binaryData![0];
        if (fileId < 0 || fileId >= total) return null;

        if (!(await setArgument2(0)).success) return null;

        final address = layout.previewBase + _previewSize * (fileId % 27);
        final preview =
            await engine.readMemoryBlockChecked(address, _previewSize);
        if (!preview.success || preview.binaryData == null) return null;
        return preview.binaryData;
      } finally {
        if (sessionStarted) {
          await invokeFunction(_funcCleanup);
          await engine.sessionEnd();
        }
      }
    });
  }

  Null _readFailed(String reason, [CommandResult? result]) {
    final detail = result?.errorMessage;
    readFileError = detail == null ? reason : '$reason: $detail';
    return null;
  }

  /// Checks that [location] can be read and points the module's functions at
  /// it, in a session that is open. Calls [fail] if it cannot.
  Future<bool> _openStorage(
    StorageLocation location,
    void Function(String reason, [CommandResult? result]) fail,
  ) async {
    if (!_canReach(location)) {
      fail('no access to this storage');
      return false;
    }
    if (location == StorageLocation.pcCard) {
      final card = await engine.read(_addrPcCard);
      final status = card.binaryData;
      if (!card.success || status == null || status.isEmpty) {
        fail('the card check got no answer', card);
        return false;
      }
      if ((status[0] & 0x01) == 0) {
        fail(
          'the module reports no card '
          '(0x${status[0].toRadixString(16).padLeft(2, '0')})',
        );
        return false;
      }
    }
    await engine.protocolReset();
    if (!await _selectStorage(location)) {
      fail('the storage could not be selected');
      return false;
    }
    await _ensureModuleVersion();
    return true;
  }

  /// Reads [file] as it is stored at [location], byte for byte, for what the
  /// module cannot be asked to load: it stages an alphabet with a length of 0.
  ///
  /// The card and the module's own designs are flash in the module's address
  /// space, laid out alike; docs/HighLevel.md section 11 has the layout.
  /// Nothing is written there.
  Future<Uint8List?> readStoredFile(
    StorageLocation location,
    EmbroideryFile file, {
    void Function(int read, int total)? progress,
  }) {
    final fail = _readFailed;
    readFileError = null;
    if (_busy) return Future.value(fail('another operation is in progress'));
    return _guarded(() async {
      var sessionStarted = false;
      try {
        if (!await _enterEmbroideryMode()) {
          return fail('the module did not answer');
        }
        sessionStarted = true;
        if (!await _openStorage(location, fail)) return null;

        final base = location == StorageLocation.pcCard
            ? _storedCard
            : _storedMemory;
        final head = await engine.readMemoryBlockChecked(base, 0x40);
        final h = head.binaryData;
        if (!head.success || h == null) return fail('storage header', head);
        if (String.fromCharCodes(h, 8, 26) != 'BERNINA EMBROIDERY') {
          return fail('the storage is not laid out as expected');
        }
        final count = _u32(h, 0x2D);
        final directory = _u32(h, 0x31) * _storedPage;
        if (count == 0 || count > 0xFF || directory > 0x10000) {
          return fail('the storage is not laid out as expected');
        }

        final listing = await engine.readMemoryBlockChecked(
          base + directory,
          count * _storedRecord,
        );
        final records = listing.binaryData;
        if (!listing.success || records == null) {
          return fail('storage directory', listing);
        }
        String nameOf(int i) => _extractName(records, i * _storedRecord + 0x1E);
        int offsetOf(int i) => _u32(records, i * _storedRecord + 2);
        // It is where the listing has it, unless the two count differently.
        final id = file.fileId;
        final at = id < count && nameOf(id) == file.fileName
            ? id
            : [for (var i = 0; i < count; i++) nameOf(i)]
                .indexOf(file.fileName);
        if (at < 0) return fail('not in the storage directory');

        final offset = offsetOf(at);
        int? next;
        for (var i = 0; i < count; i++) {
          final other = offsetOf(i);
          if (other > offset && (next == null || other < next)) next = other;
        }
        final length = next != null
            ? next - offset
            : await _lengthOfLast(base + offset);
        if (length == null || length <= 0 || length > _storedMost) {
          return fail('length of the file ($length)');
        }

        // In parts, so that one bad byte does not cost the whole file.
        final data = Uint8List(length);
        for (var done = 0; done < length;) {
          final part = length - done < _storedPart
              ? length - done
              : _storedPart;
          CommandResult? result;
          for (var attempt = 0; attempt < 3; attempt++) {
            result = await engine.readMemoryBlockChecked(
              base + offset + done,
              part,
              progress: (read, _) => progress?.call(done + read, length),
            );
            if (result.success && result.binaryData != null) break;
          }
          final bytes = result!.binaryData;
          if (!result.success || bytes == null) {
            return fail('the file, $done of $length bytes read', result);
          }
          data.setAll(done, bytes);
          done += part;
        }
        return data;
      } finally {
        if (sessionStarted) {
          await invokeFunction(_funcCleanup);
          await engine.sessionEnd();
        }
      }
    });
  }

  /// The length of the last file of a storage, which starts at [address]. No
  /// other file says where it ends. Its own first number covers most of it,
  /// and after the rest the flash is blank.
  Future<int?> _lengthOfLast(int address) async {
    final start = (await engine.readMemoryBlockChecked(address, 4)).binaryData;
    if (start == null) return null;
    final body = _u32(start, 0);
    if (body == 0 || body > _storedMost) return null;
    var length = (body + _storedPage - 1) ~/ _storedPage * _storedPage;
    for (; length < _storedMost; length += _storedPage) {
      final sum = await engine.sum(address + length, _storedPage);
      final value = int.tryParse(sum.response ?? '', radix: 16);
      if (!sum.success || value == null) return null;
      if (value == _storedPage * 0xFF) return length;
    }
    return null;
  }

  /// Where the module sees its own designs and the card, the size of a page
  /// and of a directory entry there, the most a file may be, and how much of
  /// one is read at a time.
  static const int _storedMemory = 0x280000;
  static const int _storedCard = 0x400000;
  static const int _storedPage = 0x100;
  static const int _storedRecord = 0x40;
  static const int _storedMost = 0x100000;
  static const int _storedPart = 0x4000;

  static int _u32(Uint8List data, int at) =>
      ByteData.sublistView(data, at, at + 4).getUint32(0);

  /// Downloads the full file (main data + extra data) for [fileId] at [location].
  Future<EmbroideryFile?> readEmbroideryFile(
    StorageLocation location,
    int fileId, {
    void Function(int read, int total)? progress,
  }) {
    final fail = _readFailed;
    readFileError = null;
    if (_busy) return Future.value(fail('another operation is in progress'));
    return _guarded(() async {
      var sessionStarted = false;
      try {
        if (!await _enterEmbroideryMode()) {
          return fail('the module did not answer');
        }
        sessionStarted = true;

        if (!await _openStorage(location, fail)) return null;

        var result = await setArgument1(fileId + 1);
        if (!result.success) return fail('file number', result);
        result = await setArgument2(0x01);
        if (!result.success) return fail('page number', result);
        result = await invokeFunction(0x0061); // Move to page 2
        if (!result.success) return fail('directory page', result);
        result = await invokeFunction(0x0021); // Load directory
        if (!result.success) return fail('directory', result);

        final countResult = await engine.read(layout.fileCount);
        if (!countResult.success ||
            countResult.binaryData == null ||
            countResult.binaryData!.isEmpty) {
          return fail('number of files', countResult);
        }
        final total = countResult.binaryData![0];
        if (fileId < 0 || fileId >= total) {
          return fail('file ${fileId + 1} of $total');
        }

        result = await setArgument1(fileId + 1);
        if (!result.success) return fail('file number', result);
        result = await setArgument2(0x01);
        if (!result.success) return fail('page number', result);
        result = await invokeFunction(0x0401); // Stage design
        if (!result.success) return fail('loading the design', result);

        final lengths = await engine.read(layout.fileLengths);
        if (!lengths.success ||
            lengths.binaryData == null ||
            lengths.binaryData!.length < 8) {
          return fail('length of the design', lengths);
        }
        final d = lengths.binaryData!;
        final fileDataLength =
            (d[0] << 24) | (d[1] << 16) | (d[2] << 8) | d[3];
        final fileExtraLength =
            (d[4] << 24) | (d[5] << 16) | (d[6] << 8) | d[7];
        final totalLength = fileDataLength + fileExtraLength;

        final fileResult = await engine.readMemoryBlockChecked(
            layout.fileData, totalLength,
            progress: progress);
        if (!fileResult.success || fileResult.binaryData == null) {
          return fail(
            'stitches ($fileDataLength + $fileExtraLength bytes)',
            fileResult,
          );
        }

        final all = fileResult.binaryData!;
        Uint8List? extraOut;
        if (fileExtraLength > 0 && !_isLegacyV2Module) {
          final raw = Uint8List.sublistView(all, fileDataLength, totalLength);
          if (_hasExtraDataBlock) {
            // Firmware >= 3.09 serves the trailer framed + encrypted; decrypt it
            // and drop the 8-byte frame header to expose the plaintext payload.
            final dec = Uint8List.fromList(raw);
            DesignCipher.decrypt(dec);
            extraOut =
                dec.length > 8 ? Uint8List.sublistView(dec, 8) : Uint8List(0);
          } else {
            extraOut = Uint8List.fromList(raw);
          }
        }
        return EmbroideryFile(
          fileId: fileId,
          fileData: Uint8List.sublistView(all, 0, fileDataLength),
          fileExtraData: extraOut,
        );
      } finally {
        if (sessionStarted) {
          await invokeFunction(_funcCleanup);
          await engine.sessionEnd();
        }
      }
    });
  }

  /// Deletes the file [fileId] from [location]. Returns true on success.
  Future<bool> deleteEmbroideryFile(StorageLocation location, int fileId) async {
    final result = await _guarded<bool>(() async {
      var sessionStarted = false;
      try {
        if (!await _enterEmbroideryMode()) return false;
        sessionStarted = true;

        if (!layout.writable || !_canReach(location)) return false;
        if (location == StorageLocation.pcCard && !await _pcCardPresent()) {
          return false;
        }
        await engine.protocolReset();
        if (!await _selectStorage(location)) return false;

        if (!(await invokeFunction(0x0041)).success) return false; // Prepare delete
        if (!(await setArgument1(fileId + 1)).success) return false;
        if (!(await setArgument2(0x01)).success) return false;
        if (!(await invokeFunction(0x0801, delay: timing.deleteDelay)).success) { // Execute delete
          return false;
        }
        await invokeFunction(_funcCleanup);
        return true;
      } finally {
        if (sessionStarted) {
          await invokeFunction(_funcCleanup);
          await engine.sessionEnd();
        }
      }
    });
    return result ?? false;
  }

  /// Uploads [file] (main data + preview) to [location].
  Future<CommandResult> writeEmbroideryFile(
    EmbroideryFile file,
    StorageLocation location, {
    void Function(int written, int total)? progress,
  }) async {
    if (file.fileName.isEmpty) {
      return CommandResult.failure('FileName is empty');
    }
    if (file.fileData == null || file.fileData!.isEmpty) {
      return CommandResult.failure('FileData is empty');
    }
    if (file.previewImageData == null || file.previewImageData!.isEmpty) {
      return CommandResult.failure('PreviewImageData is empty');
    }

    final result = await _guarded<CommandResult>(() async {
      var sessionStarted = false;
      try {
        if (!await _enterEmbroideryMode()) {
          return CommandResult.failure('Failed to enter embroidery mode');
        }
        sessionStarted = true;

        if (!layout.writable) {
          return CommandResult.failure(
              'Writing files is not supported on module firmware 1.xx');
        }
        if (!_canReach(location)) {
          return CommandResult.failure(
              'This module firmware gives access to the PC card only');
        }
        if (location == StorageLocation.pcCard && !await _pcCardPresent()) {
          return CommandResult.failure('No PC card present');
        }
        await engine.protocolReset();
        if (!await _selectStorage(location)) {
          return CommandResult.failure('Failed to select storage source');
        }
        await _ensureModuleVersion();

        // Firmware < 3.09 cannot store the extra-data block, so omit it; newer
        // firmware expects it framed + encrypted (see DllAnalysis.md ┬º5.1).
        final ext = file.fileExtraData;
        final List<int> wireExtra =
            (ext != null && ext.isNotEmpty && _hasExtraDataBlock)
                ? DesignCipher.frameAndEncrypt(ext)
                : const <int>[];

        final Uint8List mainBlock;
        final Uint8List previewBlock;
        try {
          mainBlock = createMainDataBlock(file, extraOverride: wireExtra);
          previewBlock = createPreviewDataBlock(file);
        } catch (e) {
          return CommandResult.failure('Failed to create data blocks: $e');
        }

        final ready = await invokeFunction(0x0011); // Prepare upload
        if (!ready.success) {
          return CommandResult.failure('Failed to ready module for upload');
        }
        if (ready.binaryData != null && ready.binaryData!.length >= 2) {
          final value = (ready.binaryData![0] << 8) | ready.binaryData![1];
          if (value == 0x8005) {
            return CommandResult.failure('Machine is full');
          }
        }

        final writeMain =
            await engine.writeMemoryBlock(layout.writeMain, mainBlock, progress: progress);
        if (!writeMain.success) {
          return CommandResult.failure(
              'Failed to write main data block: ${writeMain.errorMessage}');
        }

        final writePreview = await engine.writeMemoryBlock(
            layout.writePreview, previewBlock,
            progress: progress);
        if (!writePreview.success) {
          return CommandResult.failure(
              'Failed to write preview data block: ${writePreview.errorMessage}');
        }

        if (!(await engine.write(layout.blockSize, Uint8List.fromList([0x01])))
            .success) {
          return CommandResult.failure('Failed to write block size');
        }
        if (!(await engine.write(layout.attributes, Uint8List.fromList([0xA4])))
            .success) {
          return CommandResult.failure('Failed to write attribute');
        }
        if (!(await engine.write(layout.names, _filenameBuffer(file.fileName)))
            .success) {
          return CommandResult.failure('Failed to write filename');
        }

        final store = await invokeFunction(0x0201, delay: timing.storeDelay); // Write new file
        if (!store.success) {
          return CommandResult.failure('Failed to invoke store function 0x0201');
        }
        return CommandResult.ok(response: 'File written successfully');
      } finally {
        if (sessionStarted) {
          await invokeFunction(_funcCleanup);
          await engine.sessionEnd();
        }
      }
    });
    return result ?? CommandResult.failure('Already busy');
  }

  // ---------------------------------------------------------------------------
  // Data block builders
  // ---------------------------------------------------------------------------

  /// Builds the main upload block: 2 length-ish bytes + 166 nulls + 4-byte data
  /// length + 4-byte extra length + file data (ensured 0x80 0x81 terminated) +
  /// extra data. When [extraOverride] is supplied it replaces
  /// `file.fileExtraData` as the trailer bytes (already framed/encrypted by the
  /// caller for firmware >= 3.09).
  Uint8List createMainDataBlock(EmbroideryFile file, {List<int>? extraOverride}) {
    final data = file.fileData;
    if (data == null || data.isEmpty) {
      throw ArgumentError('FileData must not be empty');
    }

    Uint8List fileDataEx = data;
    final needsTerminator = data.length < 2 ||
        data[data.length - 2] != 0x80 ||
        data[data.length - 1] != 0x81;
    if (needsTerminator) {
      final buf = Uint8List(data.length + 2);
      buf.setRange(0, data.length, data);
      buf[data.length] = 0x80;
      buf[data.length + 1] = 0x81;
      fileDataEx = buf;
    }

    final fileDataLength = fileDataEx.length;
    final extra = extraOverride ?? file.fileExtraData;
    final fileExtraLength = extra?.length ?? 0;
    final result = Uint8List(176 + fileDataLength + fileExtraLength);
    var offset = 0;

    result[offset++] = 0x00; // (FileData.length / 5) high — kept 0 as in legacy
    result[offset++] = 0x00; // low
    offset += 166; // 166 null bytes (already zero)

    result[offset++] = (fileDataLength >> 24) & 0xFF;
    result[offset++] = (fileDataLength >> 16) & 0xFF;
    result[offset++] = (fileDataLength >> 8) & 0xFF;
    result[offset++] = fileDataLength & 0xFF;
    result[offset++] = (fileExtraLength >> 24) & 0xFF;
    result[offset++] = (fileExtraLength >> 16) & 0xFF;
    result[offset++] = (fileExtraLength >> 8) & 0xFF;
    result[offset++] = fileExtraLength & 0xFF;

    result.setRange(offset, offset + fileDataLength, fileDataEx);
    offset += fileDataLength;
    if (fileExtraLength > 0) {
      result.setRange(offset, offset + fileExtraLength, extra!);
    }
    return result;
  }

  /// Builds the preview upload block: 0x0000093EFF + 169 nulls + preview bytes.
  Uint8List createPreviewDataBlock(EmbroideryFile file) {
    final preview = file.previewImageData;
    if (preview == null || preview.isEmpty) {
      throw ArgumentError('PreviewImageData must not be empty');
    }
    final result = Uint8List(174 + preview.length);
    var offset = 0;
    result[offset++] = 0x00;
    result[offset++] = 0x00;
    result[offset++] = 0x09;
    result[offset++] = 0x3E;
    result[offset++] = 0xFF;
    offset += 169; // null bytes
    result.setRange(offset, offset + preview.length, preview);
    return result;
  }

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------

  Future<T?> _guarded<T>(Future<T?> Function() action) async {
    if (_busy) return null;
    _busy = true;
    try {
      return await action();
    } finally {
      _busy = false;
    }
  }

  Future<bool> _enterEmbroideryMode() async {
    final mode = await getCurrentSessionMode();
    if (mode == null) return false;
    if (mode == SessionMode.sewingMachine) {
      final start = await engine.sessionStart();
      if (!start.success) return false;
      // Before anything is asked of the module. On a real machine the first
      // read after the session is opened fails without it.
      await engine.protocolReset();
    }
    // Which firmware this is decides where everything else is: know it
    // before anything is read from or written to the module.
    await _ensureModuleVersion();
    return true;
  }

  /// Whether the module's functions can be pointed at [location]. Firmware
  /// 1.xx has no storage selection: its functions work on the PC card.
  bool _canReach(StorageLocation location) =>
      layout.hasStorageSelect || location == StorageLocation.pcCard;

  Future<bool> _pcCardPresent() async => await _readPcCardInserted() ?? false;

  Future<bool?> _readPcCardInserted() async {
    final result = await engine.read(_addrPcCard);
    if (!result.success ||
        result.binaryData == null ||
        result.binaryData!.isEmpty) {
      return null;
    }
    return (result.binaryData![0] & 0x01) == 0x01;
  }

  Future<bool> _selectStorage(StorageLocation location) async {
    if (!layout.hasStorageSelect) return _canReach(location);
    final func = location == StorageLocation.embroideryModuleMemory
        ? _funcSelectModule
        : _funcSelectPcCard;
    return (await invokeFunction(func)).success;
  }

  /// Read the identity fields without relying on a full 256-byte N response.
  Future<Uint8List?> _readFirmwareIdentity() async {
    final data = Uint8List(96);
    for (var offset = 0; offset < data.length; offset += 32) {
      final result = await engine.read(_addrFirmware + offset);
      final chunk = result.binaryData;
      if (!result.success || chunk == null || chunk.length < 32) return null;
      data.setRange(offset, offset + 32, chunk);
    }
    return data;
  }

  Future<void> _loadPreview(
      EmbroideryFile file, int pageIndex, bool useFastCacheLookup) async {
    final address = layout.previewBase + _previewSize * pageIndex;
    final fastKey =
        '${file.fileAttributes.toRadixString(16).padLeft(2, '0')}~${file.fileName}';

    if (useFastCacheLookup && previewCacheFastLookup.containsKey(fastKey)) {
      file.previewImageData = previewCacheFastLookup[fastKey];
      return;
    }

    final sumResult = await engine.sum(address, _previewSize);
    if (sumResult.success && sumResult.response != null) {
      final checksum = int.tryParse(sumResult.response!, radix: 16);
      if (checksum != null) {
        final key =
            '${checksum.toRadixString(16).toUpperCase()}~$fastKey';
        if (previewCache.containsKey(key)) {
          file.previewImageData = previewCache[key];
          return;
        }
      }
    }

    final previewResult = await engine.readMemoryBlock(address, _previewSize);
    if (previewResult.success &&
        previewResult.binaryData != null &&
        previewResult.binaryData!.length == _previewSize) {
      final bytes = previewResult.binaryData!;
      file.previewImageData = bytes;
      previewCacheFastLookup[fastKey] = bytes;
      var localSum = 0;
      for (final b in bytes) {
        localSum += b;
      }
      previewCache['${localSum.toRadixString(16).toUpperCase()}~$fastKey'] = bytes;
    }
  }

  String _extractName(Uint8List data, int offset) {
    final sb = StringBuffer();
    for (var j = 0; j < 32 && offset + j < data.length; j++) {
      final b = data[offset + j];
      if (b == 0x00) break;
      if (b >= 0x20 && b <= 0x7E) sb.writeCharCode(b);
    }
    return sb.toString().trim();
  }

  _NullString _readNullString(Uint8List data, int index) {
    final sb = StringBuffer();
    while (index < data.length && data[index] != 0x00) {
      if (data[index] >= 0x20 && data[index] <= 0x7E) {
        sb.writeCharCode(data[index]);
      }
      index++;
    }
    if (index < data.length && data[index] == 0x00) index++;
    return _NullString(sb.toString().trim(), index);
  }

  Uint8List _filenameBuffer(String name) {
    var bytes = utf8.encode(name);
    if (bytes.length > 31) {
      var count = 31;
      while (count > 0 && (bytes[count] & 0xC0) == 0x80) {
        count--;
      }
      bytes = utf8.encode(utf8.decode(bytes.sublist(0, count)));
    }
    final buffer = Uint8List(32);
    buffer.setRange(0, bytes.length, bytes);
    return buffer;
  }
}

class _NullString {
  final String value;
  final int next;
  const _NullString(this.value, this.next);
}
