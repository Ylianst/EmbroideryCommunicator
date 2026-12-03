import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Shared [SharedPreferences] instance, overridden at startup in `main`.
/// Null when not provided (e.g. tests), so consumers fall back to defaults
/// and simply skip persistence.
final sharedPreferencesProvider = Provider<SharedPreferences?>((ref) => null);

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
