import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import '../domain/models/firmware_info.dart';
import '../transport/transport.dart';

/// How far a burn has got.
enum BurnStage {
  /// Asking the running machine what firmware it has.
  checking,

  /// Fetching the image.
  downloading,

  /// Waiting for the machine to be switched off and on.
  powerCycle,

  /// The boot ROM has been caught: rate, processor, version and flash.
  preparing,

  /// The application flash is being written. From here on the machine cannot
  /// start until a burn has been finished.
  writing,

  /// Comparing the machine's checksum with the image's.
  verifying,
}

enum BurnFailure {
  /// The image could not be fetched, or is not the one expected.
  download,

  /// The serial port could not be opened.
  port,

  /// The machine was not switched off and on in time.
  noAnnouncement,

  /// The machine started its application before it could be stopped.
  missedStart,

  /// The exchange did not go as the protocol says it should.
  link,

  /// Something other than the sewing machine's own processor answered.
  notSewingMachine,

  /// Neither V3 nor V5 firmware.
  incompatible,

  /// The boot ROM has no way of programming the flash.
  flash,

  /// A page was reported as not programmed.
  page,

  /// Everything was sent, and the machine's checksum differs.
  checksum,

  cancelled,
}

class BurnException implements Exception {
  const BurnException(this.failure, [this.detail = '']);

  final BurnFailure failure;

  /// What happened on the wire, in English.
  final String detail;

  @override
  String toString() =>
      detail.isEmpty ? 'BurnException: ${failure.name}' : detail;
}

/// Burns the sewing machine's application flash through its boot ROM.
///
/// This is `bernina180flashtool burnapp`. Flash programming is the boot ROM's,
/// and it only answers in a window at reset: it sends "BOS" at 19200 baud,
/// waits for "EB", and starts the application if nothing comes. It runs from a
/// flash device of its own, so this works on a machine whose application is
/// damaged or missing, and a burn that was interrupted can be done again.
///
/// Every character sent is echoed, and the next may not go out before the echo
/// has come back. The pages themselves are the one exception.
class ApplicationBurner {
  ApplicationBurner(this.port, {this.patience = const Duration(seconds: 10)}) {
    _subscription = port.incoming.listen(
      (data) {
        _received.addAll(data);
        _wake();
      },
      onError: (Object error) {
        _broken = '$error';
        _wake();
      },
      onDone: () {
        _broken = 'the serial port was closed';
        _wake();
      },
    );
  }

  /// The application flash: first address and length.
  static const int first = 0x200000;
  static const int length = 0x200000;

  static const int bootRate = 19200;
  static const int fastRate = 115200;

  static const int _page = 0x100;
  static const int _identity = 0x200100;

  /// Reads B4 in the sewing machine's own address space, and something else
  /// when the embroidery module is the one answering.
  static const int _sentinel = 0x57FF80;
  static const int _sentinelSewing = 0xB4;

  /// What the ROM identifies and 'PB' has a working programmer for.
  static const Set<int> _programmable = {0x01, 0x06, 0x07, 0x08, 0x09};

  static const Map<int, int> _brr = {bootRate: 0x11, fastRate: 0x02};

  /// An open link at 19200 baud.
  final Transport port;

  /// For the waits that are not round trips. On some parts the ROM erases a
  /// 64K sector before it echoes the 'Y' for a page.
  final Duration patience;

  late final StreamSubscription<Uint8List> _subscription;
  final Queue<int> _received = Queue<int>();
  Completer<void>? _waiting;
  String? _broken;

  /// V3 and V5 firmware lay the data flash out in the way V5.04 expects.
  static bool accepts(String version) {
    final match = RegExp(r'^NMMV(\d{2})\.\d{2}$').firstMatch(version.trim());
    final major = FirmwareInfo.parseVersionCode(match?[1] ?? '');
    return major == 3 || major == 5;
  }

  Future<void> dispose() => _subscription.cancel();

  /// Burns [image], which is all of the application flash.
  ///
  /// With [resume] a machine that has no version to show is accepted: one
  /// whose earlier burn, already allowed, was broken off in its first pages.
  Future<void> burn(
    Uint8List image, {
    Duration wait = const Duration(seconds: 60),
    bool resume = false,
    void Function(BurnStage stage)? onStage,
    void Function(int done, int total)? onProgress,
    bool Function()? cancelled,
  }) async {
    if (image.length != length) {
      throw ArgumentError('The image must be the whole application flash');
    }
    void stopIfCancelled() {
      if (cancelled?.call() ?? false) {
        throw const BurnException(BurnFailure.cancelled);
      }
    }

    onStage?.call(BurnStage.powerCycle);
    await _catchAtReset(wait, stopIfCancelled);
    onStage?.call(BurnStage.preparing);
    await _raiseRate();
    // From here the ROM serves the link and nothing else.
    await _command('H', 'halt');
    try {
      await _checkProcessor();
      await _checkVersion(resume);
      await _checkFlash();
      stopIfCancelled();
    } catch (_) {
      // Nothing has been written, so let the machine start again as it was.
      await _tryRestart();
      rethrow;
    }

    await _writePages(
      image,
      () => onStage?.call(BurnStage.writing),
      onProgress,
    );

    onStage?.call(BurnStage.verifying);
    final want = image.fold(0, (sum, byte) => sum + byte) & 0xFFFFFFFF;
    final got = await _checksum(first, length);
    if (got != want) {
      throw BurnException(
        BurnFailure.checksum,
        'the machine sums to ${_hex(got, 8)} and the image to ${_hex(want, 8)}',
      );
    }
    await _tryRestart();
  }

  // ---- getting hold of the machine

  Future<void> _catchAtReset(Duration wait, void Function() check) async {
    _received.clear();
    final clock = Stopwatch()..start();
    final seen = <int>[];
    while (!_announced(seen)) {
      check();
      if (clock.elapsed >= wait) {
        throw BurnException(
          BurnFailure.noAnnouncement,
          'no "BOS" in ${wait.inSeconds} seconds',
        );
      }
      final byte = await _get(const Duration(milliseconds: 200));
      if (byte != null) seen.add(byte);
    }
    await _claim();
    // 'M': staying in the ROM. 'N': handing over to the application, which
    // means the claim came too late.
    clock.reset();
    while (clock.elapsed < const Duration(seconds: 3)) {
      final byte = await _get(const Duration(milliseconds: 500));
      if (byte == 0x4D) return _quiet();
      if (byte == 0x4E) throw const BurnException(BurnFailure.missedStart);
    }
    throw const BurnException(
      BurnFailure.link,
      'the machine took the claim and then said nothing',
    );
  }

  static bool _announced(List<int> seen) {
    if (seen.length > 3) seen.removeRange(0, seen.length - 3);
    return String.fromCharCodes(seen) == 'BOS';
  }

  Future<bool> _awaitAnnouncement(Duration limit) async {
    final clock = Stopwatch()..start();
    final seen = <int>[];
    while (clock.elapsed < limit) {
      final byte = await _get(const Duration(milliseconds: 200));
      if (byte != null) seen.add(byte);
      if (_announced(seen)) return true;
    }
    return false;
  }

  /// Answers "BOS" with "EB". The ROM echoes what it matches, sends 'Q' for
  /// what it does not, and throws one waiting byte away before it looks, so
  /// the first 'E' may need sending twice.
  Future<void> _claim() async {
    const echo = Duration(milliseconds: 250);
    final clock = Stopwatch()..start();
    while (clock.elapsed < const Duration(seconds: 2)) {
      await _send('E'.codeUnits);
      if (await _get(echo) != 0x45) continue;
      await _send('B'.codeUnits);
      if (await _get(echo) == 0x42) return;
    }
    throw const BurnException(
      BurnFailure.link,
      'the machine announced itself but did not take "EB"',
    );
  }

  /// Moves both ends to 115200. The ROM gives up on a rate the host does not
  /// follow and announces itself at 19200 again, and that will do: it is only
  /// slower.
  Future<void> _raiseRate() async {
    await _command('J${_hex(_brr[fastRate]!, 2)}', 'rate change');
    await port.setBaudRate(fastRate);
    if (await _awaitAnnouncement(const Duration(seconds: 5))) {
      try {
        await _claim();
        await _quiet();
        await _resync();
        return;
      } on BurnException {
        // Back to the rate it came up at.
      }
    }
    await port.setBaudRate(bootRate);
    if (!await _awaitAnnouncement(const Duration(seconds: 15))) {
      throw const BurnException(
        BurnFailure.link,
        'lost the machine changing rate',
      );
    }
    await _claim();
    await _quiet();
    await _resync();
  }

  // ---- is this the right machine, and can it be written

  Future<void> _checkProcessor() async {
    final value = (await _read32(_sentinel)).first;
    if (value != _sentinelSewing) {
      throw BurnException(
        BurnFailure.notSewingMachine,
        '${_hex(_sentinel, 6)} reads ${_hex(value, 2)}',
      );
    }
  }

  Future<void> _checkVersion(bool resume) async {
    final raw = await _read32(_identity);
    final end = raw.indexWhere((byte) => byte == 0 || byte == 0xFF);
    final version = String.fromCharCodes(
      end < 0 ? raw : raw.sublist(0, end),
    ).trim();
    if (accepts(version) || (resume && version.isEmpty)) return;
    throw BurnException(
      BurnFailure.incompatible,
      RegExp(r'^[\x20-\x7E]+$').hasMatch(version) ? version : '',
    );
  }

  /// Asks the flash what it is, with the same three writes the ROM makes
  /// before it programs anything, so that a part it would refuse is found out
  /// before a burn rather than in the middle of one.
  Future<void> _checkFlash() async {
    const unlockA = first + 0x5555;
    const unlockB = first + 0x2AAA;
    final savedA = await _readByte(unlockA);
    final savedB = await _readByte(unlockB);
    final before = (await _readByte(first), await _readByte(first + 1));

    await _writeByte(unlockA, 0xAA);
    await _writeByte(unlockB, 0x55);
    await _writeByte(unlockA, 0x90); // autoselect
    final (maker, device) = (
      await _readByte(first),
      await _readByte(first + 1),
    );
    await _writeByte(unlockA, 0xAA);
    await _writeByte(unlockB, 0x55);
    await _writeByte(unlockA, 0xF0); // back to reading

    for (final (address, was) in [(unlockA, savedA), (unlockB, savedB)]) {
      if (await _readByte(address) != was) await _writeByte(address, was);
    }
    final code = (maker, device) == before ? 0x0A : _romCode(maker, device);
    if (!_programmable.contains(code)) {
      throw BurnException(
        BurnFailure.flash,
        'the flash answers ${_hex(maker, 2)} ${_hex(device, 2)}',
      );
    }
  }

  /// What the ROM makes of the two identification bytes. Its tests for the
  /// maker run straight on into those for the device, and so do these.
  static int _romCode(int maker, int device) {
    if (maker != 0x01 && maker != 0x04 && maker != 0x1F) return 0x00;
    return switch (device) {
      0xAD => 0x08,
      0xD5 => 0x09,
      0xA4 when maker == 0x1F => 0x01,
      0x13 when maker == 0x1F => 0x02,
      0xDA when maker == 0x1F => 0x03,
      _ => 0x00,
    };
  }

  // ---- flash

  /// 'PB': the machine asks for a page with 'E', is told 'Y' and echoes it,
  /// takes 256 raw bytes, and answers 'O' or 'V'. Anything but 'Y' ends it.
  ///
  /// The status lags the page it belongs to and the last page has none, so it
  /// is the checksum afterwards that says whether the burn landed.
  Future<void> _writePages(
    Uint8List image,
    void Function() onAccepted,
    void Function(int done, int total)? onProgress,
  ) async {
    await _command('PB${_hex(first >> 16, 2)}', 'download');
    final ready = await _get(patience);
    if (ready == 0x56) {
      throw const BurnException(
        BurnFailure.flash,
        'the machine refused the download',
      );
    }
    _expect(ready, 'O', 'the start of the download');
    onAccepted();
    onProgress?.call(0, image.length);
    for (var offset = 0; offset < image.length; offset += _page) {
      final where = 'the page at ${_hex(first + offset, 6)}';
      _expect(await _get(patience), 'E', where);
      await _send('Y'.codeUnits);
      _expect(await _get(patience), 'Y', where);
      await _send(Uint8List.sublistView(image, offset, offset + _page));
      final status = await _get(patience);
      if (status == 0x56) {
        throw BurnException(
          BurnFailure.page,
          'a page did not program, by ${_hex(first + offset, 6)}',
        );
      }
      _expect(status, 'O', where);
      onProgress?.call(offset + _page, image.length);
    }
    _expect(await _get(patience), 'E', 'the end of the download');
    await _send('N'.codeUnits);
    _expect(await _get(patience), 'N', 'the end of the download');
  }

  Future<int> _checksum(int address, int count) async {
    await _command('L${_hex(address, 6)}${_hex(count, 6)}', 'checksum');
    // The machine adds up two megabytes before it answers.
    final digits = await _getAll(8, const Duration(seconds: 60), 'checksum');
    _expect(await _get(patience), 'O', 'the checksum');
    return _parse(digits, 'checksum');
  }

  Future<void> _tryRestart() async {
    try {
      await _command('X', 'restart');
    } catch (_) {
      // Switching it off and on does the same.
    }
  }

  // ---- reading and writing memory

  Future<Uint8List> _read32(int address) async {
    await _command('R${_hex(address, 6)}', 'read');
    final digits = await _getAll(64, patience, 'read');
    _expect(await _get(patience), 'O', 'a read');
    return Uint8List.fromList([
      for (var i = 0; i < 64; i += 2)
        _parse(digits.sublist(i, i + 2), 'read'),
    ]);
  }

  Future<int> _readByte(int address) async {
    await _command('r${_hex(address, 6)}', 'read');
    final digits = await _getAll(2, patience, 'read');
    _expect(await _get(patience), 'O', 'a read');
    return _parse(digits, 'read');
  }

  /// 'O' means that the byte read back as written, 'N' that it did not, which
  /// is what a flash command does.
  Future<void> _writeByte(int address, int value) async {
    await _command('w${_hex(address, 6)}${_hex(value, 2)}', 'write');
    final status = await _get(patience);
    if (status != 0x4E) _expect(status, 'O', 'a write');
  }

  // ---- characters

  Future<void> _command(String text, String what) async {
    for (final code in text.codeUnits) {
      await _send([code]);
      final echo = await _get(const Duration(seconds: 2));
      if (echo != code) {
        throw BurnException(
          BurnFailure.link,
          "$what: sent '${String.fromCharCode(code)}' and got ${_show(echo)}",
        );
      }
    }
  }

  /// A read abandoned by a character that is not hex: back to idle.
  Future<void> _resync() async {
    await _quiet(const Duration(milliseconds: 50));
    for (final ch in ['R', 'F', '?']) {
      try {
        await _command(ch, 'resync');
      } on BurnException {
        if (_broken != null) rethrow;
      }
    }
    await _quiet(const Duration(milliseconds: 50));
  }

  /// Reads until nothing has come for [settle].
  Future<void> _quiet([
    Duration settle = const Duration(milliseconds: 150),
  ]) async {
    final clock = Stopwatch()..start();
    while (clock.elapsed < const Duration(seconds: 3)) {
      if (await _get(settle) == null) return;
    }
  }

  Future<void> _send(List<int> data) async {
    try {
      await port.send(data is Uint8List ? data : Uint8List.fromList(data));
    } catch (error) {
      throw BurnException(BurnFailure.link, '$error');
    }
  }

  void _wake() {
    final waiting = _waiting;
    if (waiting != null && !waiting.isCompleted) waiting.complete();
  }

  /// The next byte, or null if none has come within [timeout].
  Future<int?> _get(Duration timeout) async {
    if (_received.isEmpty && _broken == null) {
      final waiting = _waiting = Completer<void>();
      final timer = Timer(timeout, _wake);
      await waiting.future;
      timer.cancel();
      _waiting = null;
    }
    if (_received.isNotEmpty) return _received.removeFirst();
    if (_broken case final broken?) {
      throw BurnException(BurnFailure.link, broken);
    }
    return null;
  }

  Future<List<int>> _getAll(int count, Duration timeout, String what) async {
    final bytes = <int>[];
    while (bytes.length < count) {
      final byte = await _get(timeout);
      if (byte == null) {
        throw BurnException(
          BurnFailure.link,
          '$what: ${bytes.length} of $count characters came back',
        );
      }
      bytes.add(byte);
    }
    return bytes;
  }

  static void _expect(int? got, String want, String what) {
    if (got == want.codeUnitAt(0)) return;
    throw BurnException(
      BurnFailure.link,
      "wanted '$want' for $what and got ${_show(got)}",
    );
  }

  static int _parse(List<int> digits, String what) {
    final text = String.fromCharCodes(digits);
    return int.tryParse(text, radix: 16) ??
        (throw BurnException(BurnFailure.link, '$what: "$text" is not hex'));
  }

  static String _show(int? byte) => byte == null
      ? 'nothing'
      : byte > 0x20 && byte < 0x7F
      ? "'${String.fromCharCode(byte)}'"
      : _hex(byte, 2);

  static String _hex(int value, int digits) =>
      value.toRadixString(16).toUpperCase().padLeft(digits, '0');
}
