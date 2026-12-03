import 'package:embroidery_communicator/services/transfer_eta.dart';
import 'package:embroidery_communicator/l10n/app_localizations_fr.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('French ETA translates durations without changing the estimate', () {
    final now = DateTime(2026, 11, 29, 23, 59, 30);
    expect(
      transferEtaText(
        startedAt: now.subtract(const Duration(seconds: 20)),
        startDone: 100,
        done: 120,
        total: 200,
        now: now,
        localizations: AppLocalizationsFr(),
      ),
      'Environ 1 min 20 s restantes · fin vers 2026-11-30 00:00:50',
    );
  });
  test(
    'ETA uses only new progress when resuming and includes next-day date',
    () {
      final now = DateTime(2026, 11, 29, 23, 59, 30);
      expect(
        transferEtaText(
          startedAt: now.subtract(const Duration(seconds: 20)),
          startDone: 100,
          done: 120,
          total: 200,
          now: now,
        ),
        'About 1m 20s remaining \u00b7 done around 2026-11-30 00:00:50',
      );
    },
  );
  test('ETA waits for measurable progress and is absent when complete', () {
    final now = DateTime(2026, 11, 29, 16);
    for (final done in [0, 100]) {
      expect(
        transferEtaText(
          startedAt: now.subtract(const Duration(seconds: 20)),
          done: done,
          total: 100,
          now: now,
        ),
        isNull,
      );
    }
  });
}
