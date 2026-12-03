import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/app_localizations.dart';

/// Shared [SharedPreferences] instance, overridden at startup in `main`.
/// Null when not provided (e.g. tests), so consumers fall back to defaults
/// and simply skip persistence.
final sharedPreferencesProvider = Provider<SharedPreferences?>((ref) => null);

final apiServerEnabledProvider = NotifierProvider<ApiServerEnabled, bool>(
  ApiServerEnabled.new,
);

class ApiServerEnabled extends Notifier<bool> {
  @override
  bool build() =>
      ref.read(sharedPreferencesProvider)?.getBool('api_server_enabled') ??
      false;

  Future<void> select(bool enabled) async {
    final saved = await ref
        .read(sharedPreferencesProvider)
        ?.setBool('api_server_enabled', enabled);
    if (saved == false) {
      throw StateError('Could not save API server preference');
    }
    state = enabled;
  }
}

/// Null follows the system language list.
final preferredLocaleProvider = NotifierProvider<PreferredLocale, Locale?>(
  PreferredLocale.new,
);

class PreferredLocale extends Notifier<Locale?> {
  @override
  Locale? build() {
    final language = ref.read(sharedPreferencesProvider)?.getString('language');
    for (final locale in AppLocalizations.supportedLocales) {
      if (locale.languageCode == language) return locale;
    }
    return null;
  }

  Future<void> select(Locale? locale) async {
    if (locale != null && !AppLocalizations.supportedLocales.contains(locale)) {
      throw ArgumentError.value(locale, 'locale', 'Unsupported language');
    }
    final prefs = ref.read(sharedPreferencesProvider);
    final saved = locale == null
        ? await prefs?.remove('language')
        : await prefs?.setString('language', locale.languageCode);
    if (saved == false) throw StateError('Could not save language preference');
    state = locale;
  }
}

/// Defaults to 115200 baud. Zero leaves the detected machine rate unchanged.
final preferredBaudRateProvider = NotifierProvider<PreferredBaudRate, int>(
  PreferredBaudRate.new,
);

class PreferredBaudRate extends Notifier<int> {
  @override
  int build() {
    final value =
        ref.read(sharedPreferencesProvider)?.getInt('baud_rate') ?? 115200;
    return [0, 19200, 57600, 115200].contains(value) ? value : 115200;
  }

  Future<void> select(int baud) async {
    if (![0, 19200, 57600, 115200].contains(baud)) {
      throw ArgumentError.value(baud, 'baud', 'Unsupported baud rate');
    }
    final saved = await ref
        .read(sharedPreferencesProvider)
        ?.setInt('baud_rate', baud);
    if (saved == false) throw StateError('Could not save baud rate preference');
    state = baud;
  }
}
