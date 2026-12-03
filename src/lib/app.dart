import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'l10n/app_localizations.dart';
import 'state/api_server.dart';
import 'state/preferences.dart';
import 'ui/screens/main_screen.dart';

/// Root application widget: theme and initial route.
class EmbroideryCommunicatorApp extends ConsumerWidget {
  const EmbroideryCommunicatorApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (apiServerSupported) ref.watch(embeddedApiServerProvider);
    return MaterialApp(
      title: 'Embroidery Communicator',
      debugShowCheckedModeBanner: false,
      locale: ref.watch(preferredLocaleProvider),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
        useMaterial3: true,
      ),
      home: const MainScreen(),
    );
  }
}
