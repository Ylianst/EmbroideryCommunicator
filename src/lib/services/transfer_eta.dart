import '../l10n/app_localizations.dart';
import '../l10n/app_localizations_en.dart';

String? transferEtaText({
  required DateTime? startedAt,
  required int done,
  required int total,
  int startDone = 0,
  DateTime? now,
  AppLocalizations? localizations,
}) {
  if (startedAt == null) return null;
  final progressed = done - startDone;
  final remaining = total - done;
  if (progressed <= 0 || remaining <= 0) return null;
  final current = now ?? DateTime.now();
  final elapsedMs = current.difference(startedAt).inMilliseconds;
  if (elapsedMs <= 0) return null;
  final duration = Duration(
    milliseconds: (remaining * elapsedMs / progressed).round(),
  );
  final finish = current.add(duration);
  final h = duration.inHours;
  final m = duration.inMinutes % 60;
  final s = duration.inSeconds % 60;
  final l10n = localizations ?? AppLocalizationsEn();
  final remainingText = h > 0
      ? l10n.dialogsEtaHoursMinutes(h, m)
      : m > 0
      ? l10n.dialogsEtaMinutesSeconds(m, s)
      : l10n.dialogsEtaSeconds(s);
  String two(int n) => n.toString().padLeft(2, '0');
  final clock =
      '${two(finish.hour)}:${two(finish.minute)}:${two(finish.second)}';
  final sameDay =
      finish.year == current.year &&
      finish.month == current.month &&
      finish.day == current.day;
  final finishText = sameDay
      ? clock
      : '${finish.year}-${two(finish.month)}-${two(finish.day)} $clock';
  return l10n.dialogsTransferEta(remainingText, finishText);
}
