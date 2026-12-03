import 'dart:typed_data';

import '../domain/models/enums.dart';
import '../domain/models/firmware_image.dart';
import '../domain/models/firmware_package.dart';
import '../l10n/app_localizations.dart';
import '../l10n/app_localizations_en.dart';
import 'command_result.dart';
import 'protocol_engine.dart';
import 'session_mode_register.dart';

enum FirmwareOperation { verify, upload, download }

typedef FirmwareProgress = void Function(int done, int total, String detail);

class FirmwareTransfer {
  FirmwareTransfer(this.engine, {AppLocalizations? localizations})
    : localizations = localizations ?? AppLocalizationsEn();

  final ProtocolEngine engine;
  final AppLocalizations localizations;
  bool requiresPowerCycle = false;

  Future<CommandResult> run({
    FirmwareImage? image,
    List<FirmwareCandidate>? candidates,
    required SessionMode target,
    required FirmwareOperation operation,
    bool fastModuleSession = false,
    FirmwareProgress? progress,
    bool Function()? cancelled,
  }) async {
    final matching =
        operation == FirmwareOperation.verify && candidates != null;
    if (candidates != null &&
        (!matching ||
            candidates.isEmpty ||
            candidates.any((candidate) => candidate.image.target != target))) {
      return CommandResult.failure(
        'Select firmware candidates for the selected target',
      );
    }
    if (operation != FirmwareOperation.download && !matching && image == null) {
      return CommandResult.failure('Select a firmware image first');
    }
    if (operation != FirmwareOperation.download &&
        !matching &&
        image?.target != target) {
      return CommandResult.failure(
        'Firmware image does not match the selected target',
      );
    }
    var moduleSession = false;
    CommandResult result;
    CommandResult? cleanup;
    try {
      result = await (() async {
        if (cancelled?.call() ?? false) return _cancelled();
        if (operation == FirmwareOperation.upload) {
          final supported = await engine.checkFirmwareUpload(
            extendedBanks:
                image?.banks.any((bank) => bank.number > 0x57) ?? false,
          );
          if (!supported.success) return supported;
        }
        final reset = await engine.protocolReset();
        if (!reset.success) return reset;
        final mode = await engine.read(SessionModeRegister.address);
        final data = mode.binaryData;
        if (!mode.success || data == null || data.length < 2) {
          return CommandResult.failure(
            'Cannot identify the connected processor',
          );
        }
        final sewing = SessionModeRegister.isSewingMachine(data);
        moduleSession = !sewing;
        if (target == SessionMode.embroideryModule && sewing) {
          final start = await engine.sessionStart();
          if (!start.success) return start;
          moduleSession = true;
        } else if (target == SessionMode.sewingMachine && !sewing) {
          final end = await engine.sessionEnd();
          if (!end.success) return end;
          moduleSession = false;
        }
        final identity = await engine.read(0x200100);
        final bytes = identity.binaryData;
        final expected = target == SessionMode.sewingMachine ? 'NMMV' : 'SRMV';
        if (!identity.success ||
            bytes == null ||
            bytes.length < 4 ||
            String.fromCharCodes(bytes.take(4)) != expected) {
          return CommandResult.failure(
            'Connected processor does not report $expected; no firmware was written',
          );
        }
        if (cancelled?.call() ?? false) return _cancelled();
        if (operation == FirmwareOperation.download) {
          return _download(target, progress, cancelled);
        }
        if (matching) {
          return _verifyCandidates(candidates, progress, cancelled);
        }
        final selectedImage = image;
        if (selectedImage == null) {
          return CommandResult.failure('Select a firmware image first');
        }
        if (operation == FirmwareOperation.verify) {
          return _verify(selectedImage, progress, cancelled);
        }
        // Connection and baud are already established. H replaces cold loader
        // capture so flash is never programmed while the application is running.
        requiresPowerCycle = true;
        final halted = await engine.prepareFirmware(
          target,
          fastModuleSession: fastModuleSession,
          cancelled: cancelled,
        );
        if (!halted.success) return halted;
        var done = 0;
        final total = selectedImage.transferBytes;
        progress?.call(0, total, localizations.dialogsProgrammingFlash);
        for (final bank in selectedImage.banks) {
          if (cancelled?.call() ?? false) return _cancelled();
          final padded = bank.paddedData();
          final pages = [
            for (var offset = 0; offset < bank.transferLength; offset += 256)
              Uint8List.sublistView(padded, offset, offset + 256),
          ];
          final written = await engine.downloadBank(
            bank.number,
            pages,
            cancelled: cancelled,
            progress: (count, _) => progress?.call(
              done + count * 256,
              total,
              localizations.dialogsProgrammingBank(_hex(bank.number, 2)),
            ),
          );
          if (!written.success) return written;
          done += bank.transferLength;
        }
        return CommandResult.ok(
          response: localizations.dialogsFirmwareUploaded,
        );
      })();
    } finally {
      // Never launch or switch away from a halted/partially programmed target.
      if (moduleSession && !requiresPowerCycle) {
        cleanup = await engine.sessionEnd();
      }
    }
    if (cleanup != null && !cleanup.success) {
      return CommandResult.failure(
        '${result.errorMessage ?? result.response}. Could not restore sewing session: '
        '${cleanup.errorMessage}',
      );
    }
    return result;
  }

  Future<CommandResult> _download(
    SessionMode target,
    FirmwareProgress? progress,
    bool Function()? cancelled,
  ) async {
    final numbers = FirmwareImage.candidateBankNumbers(target);
    final total = numbers.length * 0x10000;
    final payloads = <Uint8List>[];
    var done = 0;
    progress?.call(0, total, localizations.dialogsDownloadingBanks);
    for (final bank in numbers) {
      final payload = Uint8List(0x10000);
      for (var offset = 0; offset < payload.length; offset += 256) {
        if (cancelled?.call() ?? false) return _cancelled();
        final address = (bank << 16) + offset;
        final result = await engine.readFirmwarePage(address);
        final bytes = result.binaryData;
        if (!result.success || bytes == null || bytes.length != 256) {
          return CommandResult.failure(
            'Firmware read failed at 0x${_hex(address, 6)}: '
            '${result.errorMessage ?? "Expected exactly 256 raw bytes"}. '
            'No .BE image was created; masked R reads are not used.',
          );
        }
        payload.setRange(offset, offset + 256, bytes);
        done += 256;
        progress?.call(done, total, localizations.dialogsDownloadingBank(_hex(bank, 2)));
      }
      payloads.add(payload);
    }
    if (cancelled?.call() ?? false) return _cancelled();
    final image = FirmwareImage.snapshot(target: target, payloads: payloads);
    return CommandResult.ok(
      binaryData: image.encode(),
      response: localizations.dialogsSnapshotDownloaded(image.banks.length),
    );
  }

  Future<CommandResult> _verify(
    FirmwareImage image,
    FirmwareProgress? progress,
    bool Function()? cancelled,
  ) async {
    // Growing prefixes are increasingly expensive; weight ETA by bytes summed,
    // not by the number of checksum commands.
    final total = image.banks.length * 256 * (256 * 257 ~/ 2);
    var done = 0;
    progress?.call(0, total, localizations.dialogsComparingChecksums);
    for (final bank in image.banks) {
      final padded = bank.paddedData();
      var expected = 0;
      for (var length = 256; length <= 0x10000; length += 256) {
        if (cancelled?.call() ?? false) return _cancelled();
        for (var i = length - 256; i < length; i++) {
          expected = (expected + padded[i]) & 0xFFFFFFFF;
        }

        final result = await engine.sum(bank.address, length);
        final response = result.response;
        if (!result.success ||
            response == null ||
            !RegExp(r'^[0-9A-Fa-f]{8}$').hasMatch(response)) {
          return CommandResult.failure(
            'Checksum failed at 0x${_hex(bank.address, 6)} length 0x${_hex(length, 6)}: '
            '${result.errorMessage ?? "Invalid checksum response"}',
          );
        }
        final actual = int.parse(response, radix: 16);
        if (actual != expected) {
          return CommandResult.failure(
            'Firmware mismatch at 0x${_hex(bank.address, 6)} length 0x${_hex(length, 6)}: '
            'expected ${_hex(expected, 8)}, received ${_hex(actual, 8)}',
          );
        }
        done += length;
        progress?.call(done, total, localizations.dialogsVerifyingBank(_hex(bank.number, 2)));
      }
    }
    return CommandResult.ok(response: localizations.dialogsFirmwareVerified);
  }

  Future<CommandResult> _verifyCandidates(
    List<FirmwareCandidate> candidates,
    FirmwareProgress? progress,
    bool Function()? cancelled,
  ) async {
    final remaining = candidates.toList();
    final checksums = <FirmwareCandidate, Map<int, List<int>>>{};
    for (final candidate in candidates) {
      final banks = <int, List<int>>{};
      for (final bank in candidate.image.banks) {
        if (cancelled?.call() ?? false) return _cancelled();
        final padded = bank.paddedData();
        final sums = <int>[];
        var sum = 0;
        for (var page = 0; page < 256; page++) {
          for (var i = page * 256; i < (page + 1) * 256; i++) {
            sum = (sum + padded[i]) & 0xFFFFFFFF;
          }
          sums.add(sum);
        }
        banks[bank.address] = sums;
      }
      checksums[candidate] = banks;
    }
    final addresses =
        checksums.values.expand((banks) => banks.keys).toSet().toList()..sort();
    final total = addresses.length * 256 * (256 * 257 ~/ 2);
    var done = 0;
    progress?.call(0, total, localizations.dialogsMatchingFirmware);
    for (final address in addresses) {
      for (var page = 0; page < 256; page++) {
        if (cancelled?.call() ?? false) return _cancelled();
        final length = (page + 1) * 256;
        if (remaining.any(
          (candidate) => checksums[candidate]!.containsKey(address),
        )) {
          final result = await engine.sum(address, length);
          final response = result.response;
          if (!result.success ||
              response == null ||
              !RegExp(r'^[0-9A-Fa-f]{8}$').hasMatch(response)) {
            return CommandResult.failure(
              'Checksum failed at 0x${_hex(address, 6)} length 0x${_hex(length, 6)}: '
              '${result.errorMessage ?? "Invalid checksum response"}',
            );
          }
          final actual = int.parse(response, radix: 16);
          remaining.removeWhere((candidate) {
            final sums = checksums[candidate]![address];
            return sums != null && sums[page] != actual;
          });
          if (remaining.isEmpty) {
            return CommandResult.failure(
              'No firmware in the ZIP matches the selected target '
              '(checksum mismatch at 0x${_hex(address, 6)} length 0x${_hex(length, 6)}).',
            );
          }
        }
        done += length;
        progress?.call(
          done,
          total,
          localizations.dialogsMatchingBank(_hex(address >> 16, 2), remaining.length),
        );
      }
    }
    return CommandResult.ok(
      response: remaining.length == 1
          ? localizations.dialogsFirmwareMatch(_candidateLabel(remaining.single))
          : localizations.dialogsFirmwareMatches(
              remaining.map(_candidateLabel).join('\n'),
            ),
    );
  }

  String _candidateLabel(FirmwareCandidate candidate) {
    final model = candidate.image.target == SessionMode.embroideryModule
        ? localizations.dialogsFirmwareModuleModel
        : candidate.models.isEmpty
        ? localizations.dialogsModelNotSpecified
        : candidate.modelLabel;
    return '$model - ${candidate.image.version}'
        '${candidate.language == null ? "" : " - ${candidate.language}"} (${candidate.filename})';
  }

  static CommandResult _cancelled() =>
      CommandResult.failure('Firmware operation cancelled');
  static String _hex(int value, int width) =>
      value.toRadixString(16).toUpperCase().padLeft(width, '0');
}
