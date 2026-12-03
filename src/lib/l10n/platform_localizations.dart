import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/preferences.dart';
import 'app_localizations.dart';

AppLocalizations resolveAppLocalizations(Ref ref) {
  final locale = ref.read(preferredLocaleProvider);
  return locale == null
      ? platformLocalizations
      : lookupAppLocalizations(locale);
}

/// Resolves messages outside the widget tree using the same OS locale list and
/// fallback order as MaterialApp.
AppLocalizations get platformLocalizations => lookupAppLocalizations(
  basicLocaleListResolution(
    WidgetsBinding.instance.platformDispatcher.locales,
    AppLocalizations.supportedLocales,
  ),
);
