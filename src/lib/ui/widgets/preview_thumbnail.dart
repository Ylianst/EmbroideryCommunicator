import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Renders a 72x62, 1-bit-per-pixel machine preview bitmap (558 bytes).
///
/// Bit set = opaque black pixel; bit clear = transparent, matching the legacy
/// `ConvertPreviewDataToBitmap`.
class PreviewThumbnail extends StatelessWidget {
  const PreviewThumbnail({
    super.key,
    required this.data,
    this.size = const Size(48, 41),
  });

  final Uint8List? data;
  final Size size;

  static const int width = 72;
  static const int height = 62;

  @override
  Widget build(BuildContext context) {
    final valid = data != null && data!.length == 0x22E;
    return Container(
      width: size.width,
      height: size.height,
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border.all(color: Theme.of(context).dividerColor),
      ),
      child: valid
          ? Image(
              image: _PreviewImage(data!),
              fit: BoxFit.fill,
              filterQuality: FilterQuality.none,
              gaplessPlayback: true,
            )
          : Icon(
              Icons.image_not_supported_outlined,
              size: size.height * 0.5,
              color: Theme.of(context).disabledColor,
            ),
    );
  }
}

/// Uses Flutter's image cache to share decoded previews across rebuilds,
/// thumbnail sizes and list items recreated while scrolling.
class _PreviewImage extends ImageProvider<_PreviewImage> {
  const _PreviewImage(this.data);

  final Uint8List data;

  @override
  Future<_PreviewImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    _PreviewImage key,
    ImageDecoderCallback decode,
  ) => OneFrameImageStreamCompleter(key._decode());

  Future<ImageInfo> _decode() async {
    final rgba = Uint8List(
      PreviewThumbnail.width * PreviewThumbnail.height * 4,
    );
    for (var pixel = 0; pixel < rgba.length ~/ 4; pixel++) {
      if ((data[pixel >> 3] & (0x80 >> (pixel & 7))) != 0) {
        rgba[pixel * 4 + 3] = 0xFF;
      }
    }
    final buffer = await ui.ImmutableBuffer.fromUint8List(rgba);
    try {
      final descriptor = ui.ImageDescriptor.raw(
        buffer,
        width: PreviewThumbnail.width,
        height: PreviewThumbnail.height,
        pixelFormat: ui.PixelFormat.rgba8888,
      );
      try {
        final codec = await descriptor.instantiateCodec();
        try {
          final frame = await codec.getNextFrame();
          return ImageInfo(image: frame.image);
        } finally {
          codec.dispose();
        }
      } finally {
        descriptor.dispose();
      }
    } finally {
      buffer.dispose();
    }
  }

  @override
  bool operator ==(Object other) =>
      other is _PreviewImage && identical(other.data, data);

  @override
  int get hashCode => identityHashCode(data);
}
