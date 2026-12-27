import 'dart:convert';
import 'dart:typed_data';

import 'package:embroidery_communicator/domain/lettering/document.dart';
import 'package:embroidery_communicator/domain/lettering/jumps.dart';
import 'package:embroidery_communicator/domain/lettering/lettering_hoop.dart';
import 'package:embroidery_communicator/domain/lettering/lettering_project.dart';
import 'package:embroidery_communicator/domain/sewing/design_format.dart';
import 'package:flutter_test/flutter_test.dart';

const plain = CharStyle(family: 'Arial', size: 72);
const fancy = CharStyle(
  family: 'Times New Roman',
  size: 30.5,
  bold: true,
  italic: true,
  underline: true,
);

LetteringProject project(
  String text, {
  LetteringHoop? hoop,
  DesignFormat format = DesignFormat.pes,
  CharStyle style = plain,
}) => LetteringProject(
  document: Document(
    text: text,
    styles: List.filled(text.length, style),
    aligns: List.filled('\n'.allMatches(text).length + 1, ParagraphAlign.left),
  ),
  format: format,
  hoop: hoop,
);

void main() {
  group('a project file', () {
    void same(LetteringProject a, LetteringProject b) {
      expect(b.document.text, a.document.text);
      expect(b.document.styles, a.document.styles);
      expect(b.document.aligns, a.document.aligns);
      expect((b.format, b.hoop, b.jumps), (a.format, a.hoop, a.jumps));
      expect(b.document.flow, a.document.flow);
      expect(b.document.sideways, a.document.sideways);
    }

    test('gives back all that was put in it', () {
      const text = 'Aé\n\n刺繍 "😀"\\';
      same(
        LetteringProject(
          document: Document(
            text: text,
            styles: [
              for (var i = 0; i < text.length; i++)
                i < 3 || i > 6 ? plain : fancy,
            ],
            aligns: const [
              ParagraphAlign.fill,
              ParagraphAlign.right,
              ParagraphAlign.center,
            ],
          ),
          format: DesignFormat.jef,
          hoop: const LetteringHoop(155, 260.5),
          jumps: JumpSide.below,
        ),
        LetteringProject.decode(
          LetteringProject(
            document: Document(
              text: text,
              styles: [
                for (var i = 0; i < text.length; i++)
                  i < 3 || i > 6 ? plain : fancy,
              ],
              aligns: const [
                ParagraphAlign.fill,
                ParagraphAlign.right,
                ParagraphAlign.center,
              ],
            ),
            format: DesignFormat.jef,
            hoop: const LetteringHoop(155, 260.5),
            jumps: JumpSide.below,
          ).encode(),
        ),
      );
      for (final flow in TextFlow.values) {
        for (final sideways in [false, true]) {
          final columns = LetteringProject(
            document: project(
              '刺\nA',
            ).document.flowing(flow, sideways: sideways),
            format: DesignFormat.pes,
          );
          same(columns, LetteringProject.decode(columns.encode()));
        }
      }
      final empty = LetteringProject(
        document: Document.empty(),
        format: DesignFormat.pes,
      );
      same(empty, LetteringProject.decode(empty.encode()));
    });

    test('that cannot be read says why', () {
      Matcher says(LetteringError why) => throwsA(
        isA<LetteringException>().having((e) => e.error, 'error', why),
      );
      Object? decode(Object? json) =>
          LetteringProject.decode(utf8.encode(jsonEncode(json)));
      Map<String, Object?> good() =>
          jsonDecode(utf8.decode(project('ab').encode()))
              as Map<String, Object?>;

      expect(
        () => LetteringProject.decode(Uint8List.fromList([0xFF, 0, 1])),
        says(LetteringError.notLettering),
      );
      expect(
        () => LetteringProject.decode(Uint8List(0)),
        says(LetteringError.notLettering),
      );
      expect(() => decode([1]), says(LetteringError.notLettering));
      expect(() => decode({'text': 'a'}), says(LetteringError.notLettering));
      expect(() => decode(good()..['version'] = 2), says(LetteringError.newer));
      for (final (key, value) in [
        ('runs', null),
        ('runs', [3]),
        (
          'runs',
          [
            {'text': 'a', 'font': 'Arial', 'size': 0},
          ],
        ),
        ('aligns', <String>[]),
        ('aligns', ['sideways']),
        ('format', 'xyz'),
        ('hoop', {'width': 100}),
        ('jumps', 'sideways'),
        ('hoop', {'width': 100, 'height': -5}),
      ]) {
        expect(
          () => decode(good()..[key] = value),
          says(LetteringError.damaged),
          reason: '$key: $value',
        );
      }
    });
  });

  test('a design is called by the first words of its text', () {
    expect(suggestedName('Hello, big wide world!'), 'Hello_big_wide');
    expect(suggestedName('刺繍'), '刺繍');
    expect(suggestedName(' ...'), 'lettering');
  });
}
