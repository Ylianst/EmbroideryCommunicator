import 'dart:convert';

import 'package:flutter/widgets.dart' show StringCharacters;
import 'package:flutter/foundation.dart';

import '../sewing/design_format.dart';
import 'document.dart';
import 'jumps.dart';
import 'lettering_hoop.dart';

/// Why saved text could not be read.
enum LetteringError { notLettering, newer, damaged }

class LetteringException implements Exception {
  final LetteringError error;
  const LetteringException(this.error);

  @override
  String toString() => 'LetteringException(${error.name})';
}

/// What saved text keeps: the text with its formatting, the hoop, and which
/// way the jumps go.
///
/// The file is JSON, the same as Embroidery Font Converter's projects, so that
/// each program opens what the other saved. [format] is that program's choice
/// of stitch file; here it is only passed on.
///
///     {
///       "kind": "embroidery font converter project",
///       "version": 1,
///       "format": "pes",
///       "hoop": {"width": 100, "height": 130},
///       "jumps": "above",
///       "flow": "columnsFromRight",
///       "sideways": true,
///       "aligns": ["left", "center"],
///       "runs": [{"text": "One\nTwo", "font": "Arial", "size": 72, "bold": true}]
///     }
///
/// There is an alignment for each paragraph, and a run for each stretch of
/// text in one style. A hoop, or a style, that isn't there is off, and without
/// "jumps" they go straight from one letter to the next. Without "flow" the lines
/// go across; in columns, "sideways" is for western letters on their side.
@immutable
class LetteringProject {
  const LetteringProject({
    required this.document,
    this.format = DesignFormat.pes,
    this.hoop,
    this.jumps,
  });

  /// What the files' names end with.
  static const extension = 'lettering';

  static const _kind = 'embroidery font converter project';
  static const _version = 1;

  final Document document;
  final DesignFormat format;
  final LetteringHoop? hoop;
  final JumpSide? jumps;

  Uint8List encode() {
    final hoop = this.hoop;
    final json = {
      'kind': _kind,
      'version': _version,
      'format': format.name,
      if (hoop != null) 'hoop': {'width': hoop.width, 'height': hoop.height},
      'jumps': ?jumps?.name,
      if (document.flow != TextFlow.across) 'flow': document.flow.name,
      if (document.sideways) 'sideways': true,
      'aligns': [for (final a in document.aligns) a.name],
      'runs': [
        for (final (from, to) in document.runs(0, document.length))
          {
            'text': document.text.substring(from, to),
            'font': document.styles[from].family,
            'size': document.styles[from].size,
            if (document.styles[from].bold) 'bold': true,
            if (document.styles[from].italic) 'italic': true,
            if (document.styles[from].underline) 'underline': true,
          },
      ],
    };
    return utf8.encode('${const JsonEncoder.withIndent('  ').convert(json)}\n');
  }

  /// Throws a [LetteringException] if [bytes] are not saved text that this can
  /// read.
  factory LetteringProject.decode(Uint8List bytes) {
    final Object? json;
    try {
      json = jsonDecode(utf8.decode(bytes));
    } on FormatException {
      throw const LetteringException(LetteringError.notLettering);
    }
    if (json is! Map || json['kind'] != _kind) {
      throw const LetteringException(LetteringError.notLettering);
    }
    final version = json['version'];
    if (version is int && version > _version) {
      throw const LetteringException(LetteringError.newer);
    }
    try {
      final text = StringBuffer();
      final styles = <CharStyle>[];
      for (final run in json['runs'] as List) {
        final piece = (run['text'] as String)
            .replaceAll('\r\n', '\n')
            .replaceAll('\r', '\n');
        final size = (run['size'] as num).toDouble();
        if (!(size >= 4 && size <= 1000)) throw const FormatException();
        final style = CharStyle(
          family: run['font'] as String,
          size: size,
          bold: run['bold'] == true,
          italic: run['italic'] == true,
          underline: run['underline'] == true,
        );
        text.write(piece);
        styles.addAll(List.filled(piece.length, style));
      }
      final aligns = [
        for (final a in json['aligns'] as List)
          ParagraphAlign.values.byName(a as String),
      ];
      if (aligns.length != '\n'.allMatches(text.toString()).length + 1) {
        throw const FormatException();
      }
      final sides = json['hoop'] as Map?;
      final hoop = sides == null
          ? null
          : LetteringHoop(
              (sides['width'] as num).toDouble(),
              (sides['height'] as num).toDouble(),
            );
      if (hoop != null && !hoop.isSensible) throw const FormatException();
      return LetteringProject(
        document: Document(
          text: text.toString(),
          styles: styles,
          aligns: aligns,
          flow: switch (json['flow']) {
            null => TextFlow.across,
            final name => TextFlow.values.byName(name as String),
          },
          sideways: json['sideways'] == true,
        ),
        format: DesignFormat.values.byName(json['format'] as String),
        hoop: hoop,
        jumps: switch (json['jumps']) {
          null => null,
          final name => JumpSide.values.byName(name as String),
        },
      );
    } catch (_) {
      // Whatever was missing, or of the wrong kind.
      throw const LetteringException(LetteringError.damaged);
    }
  }
}

/// The first few words of [text], as a file name: letters and digits of any
/// script, and nothing a file name can't have. Japanese has no spaces, so a
/// long run of letters is cut short.
String suggestedName(String text) {
  final words = text
      .replaceAll(RegExp(r'[^\p{L}\p{M}\p{N}]+', unicode: true), ' ')
      .trim()
      .split(' ')
      .where((w) => w.isNotEmpty)
      .take(3)
      .join('_');
  return words.isEmpty ? 'lettering' : words.characters.take(40).toString();
}
