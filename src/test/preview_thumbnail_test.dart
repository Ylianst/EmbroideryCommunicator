import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:embroidery_communicator/ui/widgets/preview_thumbnail.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<ImageInfo> _resolve(ImageProvider provider) {
  final completer = Completer<ImageInfo>();
  final stream = provider.resolve(ImageConfiguration.empty);
  late ImageStreamListener listener;
  listener = ImageStreamListener(
    (info, _) {
      stream.removeListener(listener);
      completer.complete(info);
    },
    onError: (Object error, StackTrace? stack) {
      stream.removeListener(listener);
      completer.completeError(error, stack);
    },
  );
  stream.addListener(listener);
  return completer.future;
}

Future<ImageInfo> _showPreview(
  WidgetTester tester,
  Uint8List data, {
  Size size = const Size(48, 41),
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Center(
        child: PreviewThumbnail(data: data, size: size),
      ),
    ),
  );
  final provider = tester.widget<Image>(find.byType(Image)).image;
  final info = await tester.runAsync(() => _resolve(provider));
  await tester.pump();
  return info!;
}

void main() {
  testWidgets('decodes MSB-first pixels, row boundaries and transparency', (
    tester,
  ) async {
    final data = Uint8List(558)
      ..[0] = 0x81
      ..[8] = 0x01
      ..[9] = 0x80
      ..[557] = 0x01;
    final info = await _showPreview(tester, data);
    addTearDown(info.dispose);
    expect(info.image.width, 72);
    expect(info.image.height, 62);
    final bytes = (await tester.runAsync(
      () => info.image.toByteData(format: ui.ImageByteFormat.rawRgba),
    ))!.buffer.asUint8List();
    List<int> pixel(int x, int y) {
      final offset = (y * 72 + x) * 4;
      return bytes.sublist(offset, offset + 4);
    }

    for (final (x, y) in [(0, 0), (7, 0), (71, 0), (0, 1), (71, 61)]) {
      expect(pixel(x, y), [0, 0, 0, 255], reason: 'Pixel ($x, $y)');
    }
    for (final (x, y) in [(1, 0), (8, 0), (1, 1), (0, 61), (70, 61)]) {
      expect(pixel(x, y), [0, 0, 0, 0], reason: 'Pixel ($x, $y)');
    }
  });

  testWidgets(
    'reuses the decoded image across sizes and scrolling recreation',
    (tester) async {
      final data = Uint8List(558)..[0] = 0xff;
      final first = await _showPreview(tester, data);
      addTearDown(first.dispose);
      final resized = await _showPreview(
        tester,
        data,
        size: const Size(96, 82),
      );
      addTearDown(resized.dispose);
      expect(resized.image.isCloneOf(first.image), isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
      final recreated = await _showPreview(tester, data);
      addTearDown(recreated.dispose);
      expect(recreated.image.isCloneOf(first.image), isTrue);

      final replacement = await _showPreview(tester, Uint8List(558));
      addTearDown(replacement.dispose);
      expect(replacement.image.isCloneOf(first.image), isFalse);
      final pixels = await tester.runAsync(
        () => replacement.image.toByteData(format: ui.ImageByteFormat.rawRgba),
      );
      expect(pixels!.getUint32(0), 0);
    },
  );

  testWidgets('keeps the placeholder for missing or invalid previews', (
    tester,
  ) async {
    for (final data in [null, Uint8List(557), Uint8List(559)]) {
      await tester.pumpWidget(MaterialApp(home: PreviewThumbnail(data: data)));
      expect(find.byIcon(Icons.image_not_supported_outlined), findsOneWidget);
      expect(find.byType(Image), findsNothing);
    }
  });
}
