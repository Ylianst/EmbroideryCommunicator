import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/sewing/design_reader.dart';
import '../domain/sewing/hoop.dart';
import '../domain/sewing/sewing_design.dart';
import '../l10n/app_localizations.dart';
import '../l10n/platform_localizations.dart';
import '../protocol/xystitch/xystitch_block.dart';
import '../protocol/xystitch/xystitch_job.dart';
import '../protocol/xystitch/xystitch_link.dart';
import 'session.dart';

/// What the Remote Control Embroidery tab shows. It is kept here so that the
/// design and the job are still there after looking at another tab.
class RemoteEmbroideryState {
  /// The design as it was read, or null.
  final SewingDesign? design;

  /// Clockwise, 0 to 359.
  final int degrees;
  final int percent;
  final Hoop hoop;

  /// [design] turned, sized and centred: what is drawn and what is sewn.
  final SewingDesign? placed;

  final bool sewing;
  final bool stopping;
  final SewingProgress? progress;

  /// What the machine is waiting for, or how the last job ended.
  final String? message;
  final bool failed;

  const RemoteEmbroideryState({
    this.design,
    this.degrees = 0,
    this.percent = 100,
    this.hoop = Hoop.large,
    this.placed,
    this.sewing = false,
    this.stopping = false,
    this.progress,
    this.message,
    this.failed = false,
  });

  bool get fits => placed?.fits(hoop.width, hoop.height) ?? true;

  /// The machine is waiting for its presser foot to be lowered. It does not
  /// say when that has been done, so this is true until it has begun to sew.
  bool get footUp =>
      sewing && !stopping && (message?.startsWith(Xystitch.footUp) ?? false);

  /// Keeps the design and its placement, and nothing about a job.
  RemoteEmbroideryState _idle({String? message, bool failed = false}) =>
      RemoteEmbroideryState(
        design: design,
        degrees: degrees,
        percent: percent,
        hoop: hoop,
        placed: placed,
        message: message,
        failed: failed,
      );

  RemoteEmbroideryState _job({
    bool? stopping,
    SewingProgress? progress,
    String? message,
  }) => RemoteEmbroideryState(
    design: design,
    degrees: degrees,
    percent: percent,
    hoop: hoop,
    placed: placed,
    sewing: true,
    stopping: stopping ?? this.stopping,
    progress: progress ?? this.progress,
    message: message,
  );
}

final remoteEmbroideryProvider =
    NotifierProvider<RemoteEmbroideryNotifier, RemoteEmbroideryState>(
      RemoteEmbroideryNotifier.new,
    );

class RemoteEmbroideryNotifier extends Notifier<RemoteEmbroideryState> {
  static const minPercent = 10;
  static const maxPercent = 400;

  AppLocalizations get _l10n => resolveAppLocalizations(ref);

  @override
  RemoteEmbroideryState build() => const RemoteEmbroideryState();

  void openExp(Uint8List data, String name) =>
      _open(() => readExpDesign(data, name), name);

  void openPes(Uint8List data, String name) =>
      _open(() => readPesDesign(data, name), name);

  /// A file that cannot be read leaves the design that is there alone.
  void _open(SewingDesign Function() read, String name) {
    if (state.sewing) return;
    try {
      final design = read();
      state = RemoteEmbroideryState(
        design: design,
        hoop: state.hoop,
        placed: design.placed(),
      );
    } on DesignFormatException catch (e) {
      state = state._idle(
        message: switch (e.error) {
          DesignError.notExp => _l10n.remoteNotExp(name),
          DesignError.notPes => _l10n.remoteNotPes(name),
          DesignError.cutShort => _l10n.remoteCutShort(name),
          DesignError.noStitches => _l10n.remoteNoStitches(name),
        },
        failed: true,
      );
    }
  }

  void rotate(int clockwise) =>
      _place(degrees: (state.degrees + clockwise) % 360);

  void resetSize() => _place(percent: 100);

  void resize(int change) => _place(
    percent: (state.percent + change).clamp(minPercent, maxPercent),
  );

  void _place({int? degrees, int? percent}) {
    final design = state.design;
    if (design == null || state.sewing) return;
    final turn = degrees ?? state.degrees;
    final size = percent ?? state.percent;
    state = RemoteEmbroideryState(
      design: design,
      degrees: turn,
      percent: size,
      hoop: state.hoop,
      placed: design.placed(degrees: turn, percent: size),
    );
  }

  void nextHoop() {
    if (state.sewing) return;
    state = RemoteEmbroideryState(
      design: state.design,
      degrees: state.degrees,
      percent: state.percent,
      hoop: state.hoop.next,
      placed: state.placed,
    );
  }

  /// Ends the job, as soon as the machine's firmware can.
  void stop() {
    if (!state.sewing || state.stopping) return;
    state = state._job(stopping: true, message: _l10n.remoteStopping);
  }

  Future<void> embroider() async {
    final design = state.placed;
    if (design == null || state.sewing || !state.fits) return;
    if (design.threads.length > Xystitch.maxThreads) {
      state = state._idle(
        message: _l10n.remoteTooManyThreads(Xystitch.maxThreads),
        failed: true,
      );
      return;
    }
    state = state._idle()._job(message: _l10n.remotePreparing);
    String message;
    var failed = true;
    try {
      final complete = await ref
          .read(machineSessionProvider.notifier)
          .sew(
            design,
            stopRequested: () => !ref.mounted || state.stopping,
            onWaiting: (text) {
              if (!ref.mounted) return;
              // What to press is still worth knowing once Stop was pressed,
              // but not instead of what that leaves to do.
              if (!state.stopping) state = state._job(message: text);
            },
            onProgress: (progress) {
              if (!ref.mounted) return;
              state = state._job(
                progress: progress,
                message: state.stopping ? state.message : null,
              );
            },
          );
      if (!ref.mounted) return;
      final done = state.progress;
      message = complete
          ? _l10n.remoteFinished(design.stitchCount)
          : _l10n.remoteStopped(done?.sewn ?? 0, design.stitchCount);
      failed = false;
    } on XystitchException catch (e) {
      if (!ref.mounted) return;
      message = switch (e.failure) {
        XystitchFailure.noAnswer => _l10n.remoteNoAnswer,
        XystitchFailure.notSupported => _l10n.remoteNotSupported,
        XystitchFailure.lost => _l10n.remoteLost,
        XystitchFailure.refused => _l10n.remoteRefused(e.detail),
        // The machine's own words, as the protocol asks.
        XystitchFailure.aborted => _l10n.remoteAborted(e.detail),
        XystitchFailure.doesNotFit => _l10n.remoteFittedHoopTooSmall(e.detail),
      };
    } catch (_) {
      if (!ref.mounted) return;
      message = _l10n.remoteLost;
    }
    state = state._idle(message: message, failed: failed);
  }
}
