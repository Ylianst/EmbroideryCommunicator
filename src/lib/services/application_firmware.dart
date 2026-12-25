import 'dart:async';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../protocol/application_burner.dart';

/// The application firmware the Firmware menu can install, newest first.
enum ApplicationFirmware {
  v508(
    '5.08',
    '495978b3772b83c8bd1fd4bfe9e7db57943c82e10f957580daaae774c5b1fc58',
  ),
  v507(
    '5.07',
    'e3fdc30f111e0ea0fb15261d04bf9b71926895806503edc921746a8ef6dcb8cf',
  ),
  v506(
    '5.06',
    '2cb2aa13f13e3a8fe4b2f0a766f22682f97addcad39dd16bb348ec038b615fe3',
  ),
  v505(
    '5.05',
    'd22eabb80c72c8f0c2396a07c987d370328a583d3d7d426580624536ea4a4c4f',
  ),
  v504(
    '5.04',
    '0005920ba91fd52c2d4f582874095986bf85c0f324769d8287af882b9fa4ae13',
  );

  const ApplicationFirmware(this.version, this.sha256Hex);

  final String version;

  /// What the file has to be. Half a download, or an error page in its place,
  /// must never reach the machine.
  final String sha256Hex;

  Uri get url => Uri.parse(
    'https://deadhat.com/artista180firmware/v${version}_app_on_v3.bin',
  );

  /// A picture of the machine's whole 16 MiB address space.
  static const int size = 0x1000000;

  /// Downloads the file, checks it, and returns the application flash in it.
  Future<Uint8List> fetch({
    http.Client? client,
    String? expected,
    Duration stall = const Duration(seconds: 30),
    void Function(int done, int total)? onProgress,
    bool Function()? cancelled,
  }) async {
    final connection = client ?? http.Client();
    try {
      final response = await connection
          .send(http.Request('GET', url))
          .timeout(stall);
      if (response.statusCode != 200) {
        throw BurnException(
          BurnFailure.download,
          'HTTP ${response.statusCode}',
        );
      }
      final data = Uint8List(size);
      var done = 0;
      onProgress?.call(0, size);
      await for (final chunk in response.stream.timeout(stall)) {
        if (cancelled?.call() ?? false) {
          throw const BurnException(BurnFailure.cancelled);
        }
        if (done + chunk.length > size) {
          throw const BurnException(
            BurnFailure.download,
            'the file is too long',
          );
        }
        data.setAll(done, chunk);
        done += chunk.length;
        onProgress?.call(done, size);
      }
      if (done != size) {
        throw BurnException(
          BurnFailure.download,
          '$done of $size bytes arrived',
        );
      }
      if (await compute(_digest, data) != (expected ?? sha256Hex)) {
        throw const BurnException(
          BurnFailure.download,
          'the file is not the one expected (SHA-256)',
        );
      }
      return Uint8List.sublistView(
        data,
        ApplicationBurner.first,
        ApplicationBurner.first + ApplicationBurner.length,
      );
    } on BurnException {
      rethrow;
    } catch (error) {
      throw BurnException(BurnFailure.download, '$error');
    } finally {
      connection.close();
    }
  }

  static String _digest(Uint8List data) => sha256.convert(data).toString();
}

typedef FirmwareFetcher =
    Future<Uint8List> Function({
      void Function(int done, int total)? onProgress,
      bool Function()? cancelled,
    });

final applicationFirmwareProvider =
    Provider.family<FirmwareFetcher, ApplicationFirmware>(
      (ref, firmware) =>
          ({onProgress, cancelled}) =>
              firmware.fetch(onProgress: onProgress, cancelled: cancelled),
    );
