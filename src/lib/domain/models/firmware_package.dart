import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'enums.dart';
import 'firmware_image.dart';

class FirmwareCandidate {
  const FirmwareCandidate({
    required this.filename,
    required this.image,
    required this.models,
    required this.language,
  });

  final String filename;
  final FirmwareImage image;
  final List<String> models;
  final String? language;

  String get modelLabel => image.target == SessionMode.embroideryModule
      ? 'Embroidery module'
      : models.isEmpty
      ? 'Model not specified'
      : 'Artista ${models.join(" / ")}';

  String get label =>
      '$modelLabel - ${image.version}'
      '${language == null ? "" : " - $language"} ($filename)';
}

/// Reads the vendor's language/model mappings without extracting or running files.
class FirmwarePackage {
  static List<FirmwareCandidate> decode(Uint8List bytes) {
    final archive = ZipDecoder().decodeBytes(bytes, verify: true);
    final files = <String, ArchiveFile>{};
    for (final file in archive.files.where((file) => file.isFile)) {
      final name = file.name.replaceAll(r'\', '/').toLowerCase();
      if (files.containsKey(name)) {
        throw FormatException('Duplicate ZIP entry: ${file.name}');
      }
      files[name] = file;
    }
    final indexes = files.keys.where(
      (name) => name.split('/').last == 'updatebe.ini',
    );
    if (indexes.isEmpty) {
      throw const FormatException(
        'ZIP contains no UpdateBE.ini firmware index',
      );
    }
    final candidates = <String, FirmwareCandidate>{};
    var decodedBytes = 0;

    ArchiveFile requireFile(String path) =>
        files[path.toLowerCase()] ??
        (throw FormatException('ZIP is missing $path'));

    String textFile(String path) {
      final file = requireFile(path);
      if (file.size > 0x10000) {
        throw FormatException('Firmware configuration is too large: $path');
      }
      return latin1.decode(file.content);
    }

    for (final index in indexes) {
      final directory = index.substring(0, index.lastIndexOf('/') + 1);
      var section = '';
      for (final line in const LineSplitter().convert(textFile(index))) {
        final trimmed = line.trim();
        if (trimmed.startsWith('[') && trimmed.endsWith(']')) {
          section = trimmed.toLowerCase();
          continue;
        }
        if (section != '[languages]' && section != '[embroidery]') continue;
        final fields = _fields(line);
        if (fields.isEmpty) continue;
        if (fields.length != 2) {
          throw FormatException('Invalid firmware index entry: $line');
        }
        final language = section == '[languages]' ? fields[0] : null;
        final configPath = '$directory${fields[1]}'.replaceAll(r'\', '/');
        final configDirectory = configPath.substring(
          0,
          configPath.lastIndexOf('/') + 1,
        );
        for (final row in const LineSplitter().convert(textFile(configPath))) {
          final mapping = _fields(row);
          if (mapping.isEmpty) continue;
          if (mapping.length < 2 || mapping.length > 3) {
            throw FormatException('Invalid firmware mapping: $row');
          }
          final path = '$configDirectory${mapping[0]}'.replaceAll(r'\', '/');
          final key = path.toLowerCase();
          final previous = candidates[key];
          final FirmwareImage image;
          if (previous != null) {
            image = previous.image;
            if (previous.language != language) {
              throw FormatException('Conflicting language mappings for $path');
            }
          } else {
            final file = requireFile(path);
            decodedBytes += file.size;
            if (file.size > 0x1000808 || decodedBytes > 128 * 1024 * 1024) {
              throw const FormatException('ZIP firmware images are too large');
            }
            image = FirmwareImage.decode(Uint8List.fromList(file.content));
          }
          final target = language == null
              ? SessionMode.embroideryModule
              : SessionMode.sewingMachine;
          if (image.target != target ||
              mapping[1].split(' ').first != image.version) {
            throw FormatException('Firmware identity does not match $path');
          }
          final models = {...?previous?.models};
          if (mapping.length == 3) models.add(mapping[2]);
          candidates[key] = FirmwareCandidate(
            filename: path,
            image: image,
            models: List.unmodifiable(models.toList()..sort()),
            language: language,
          );
        }
      }
    }
    if (candidates.isEmpty) {
      throw const FormatException(
        'ZIP contains no supported application firmware',
      );
    }
    return List.unmodifiable(
      candidates.values.toList()..sort((a, b) => a.label.compareTo(b.label)),
    );
  }

  static List<String> _fields(String line) =>
      RegExp(r'"([^"]*)"').allMatches(line).map((match) => match[1]!).toList();
}
