import 'dart:typed_data';

import 'package:embroidery_communicator/app.dart';
import 'package:embroidery_communicator/domain/exp/exp_parser.dart';
import 'package:embroidery_communicator/l10n/app_localizations.dart';
import 'package:embroidery_communicator/l10n/platform_localizations.dart';
import 'package:embroidery_communicator/protocol/machine_controller.dart';
import 'package:embroidery_communicator/protocol/protocol_timing.dart';
import 'package:embroidery_communicator/state/port_providers.dart';
import 'package:embroidery_communicator/state/preferences.dart';
import 'package:embroidery_communicator/state/session.dart';
import 'package:embroidery_communicator/transport/port_discovery.dart';
import 'package:embroidery_communicator/ui/screens/viewer_screen.dart';
import 'package:embroidery_communicator/ui/screens/memory_dump_screen.dart';
import 'package:embroidery_communicator/ui/firmware_dialog.dart';
import 'package:embroidery_communicator/ui/widgets/embroidery_file_tile.dart';
import 'package:embroidery_communicator/domain/models/embroidery_file.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_machine.dart';

class _Ports implements PortDiscovery {
  @override
  List<String> listPorts() => ['COM-TEST'];
  @override
  Stream<List<String>> watch({
    Duration interval = const Duration(seconds: 2),
  }) => const Stream.empty();
  @override
  Future<bool> requestPort() async => false;
  @override
  void dispose() {}
}

class _FailingLocale extends PreferredLocale {
  @override
  Future<void> select(Locale? locale) async {
    throw StateError('Preference storage unavailable');
  }
}

void main() {
  testWidgets(
    'Settings saves language, restores it, and can follow the OS again',
    (tester) async {
      tester.platformDispatcher.localesTestValue = [const Locale('en')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      Widget app() => ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: const EmbroideryCommunicatorApp(),
      );

      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(SubmenuButton, 'File'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Settings…'));
      await tester.pumpAndSettle();
      expect(find.text('System default'), findsOneWidget);

      await tester.tap(find.byType(DropdownButton<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Français').last);
      await tester.pumpAndSettle();
      expect(find.text('Paramètres'), findsOneWidget);
      expect(find.text('Fermer'), findsOneWidget);
      expect(find.widgetWithText(SubmenuButton, 'Fichier'), findsOneWidget);
      expect(prefs.getString('language'), 'fr');
      final container = ProviderScope.containerOf(
        tester.element(find.byType(EmbroideryCommunicatorApp)),
      );
      await tester.runAsync(
        () => container.read(machineSessionProvider.notifier).disconnect(),
      );
      expect(container.read(machineSessionProvider).message, 'Déconnecté');

      await tester.pumpWidget(const SizedBox.shrink());
      await prefs.reload();
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      expect(find.widgetWithText(SubmenuButton, 'Fichier'), findsOneWidget);
      await tester.tap(find.widgetWithText(SubmenuButton, 'Fichier'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Paramètres…'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
            .value,
        'fr',
      );

      await tester.tap(find.byType(DropdownButton<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('English').last);
      await tester.pumpAndSettle();
      expect(find.text('Settings'), findsOneWidget);
      expect(prefs.getString('language'), 'en');

      await tester.tap(find.byType(DropdownButton<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('System default').last);
      await tester.pumpAndSettle();
      expect(prefs.containsKey('language'), isFalse);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      await prefs.reload();
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      tester.platformDispatcher.localesTestValue = [const Locale('fr', 'CA')];
      await tester.pumpAndSettle();
      expect(find.widgetWithText(SubmenuButton, 'Fichier'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Settings shows save errors and keeps the previous language', (
    tester,
  ) async {
    tester.platformDispatcher.localesTestValue = [const Locale('en')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [preferredLocaleProvider.overrideWith(_FailingLocale.new)],
        child: const EmbroideryCommunicatorApp(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(SubmenuButton, 'File'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Settings…'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DropdownButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Français').last);
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Could not save language preference:'),
      findsOneWidget,
    );
    expect(find.widgetWithText(SubmenuButton, 'File'), findsOneWidget);
    expect(
      tester
          .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
          .value,
      '',
    );
    expect(tester.takeException(), isNull);
  });

  test(
    'an unavailable saved language falls back to system selection',
    () async {
      SharedPreferences.setMockInitialValues({'language': 'de'});
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      );
      addTearDown(container.dispose);
      expect(container.read(preferredLocaleProvider), isNull);
    },
  );

  for (final region in ['FR', 'CA']) {
    testWidgets(
      'French $region OS locale localizes menus and connection dialog',
      (tester) async {
        tester.platformDispatcher.localesTestValue = [Locale('fr', region)];
        addTearDown(tester.platformDispatcher.clearLocalesTestValue);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [portDiscoveryProvider.overrideWithValue(_Ports())],
            child: const EmbroideryCommunicatorApp(),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.widgetWithText(SubmenuButton, 'Fichier'), findsOneWidget);
        expect(find.widgetWithText(SubmenuButton, 'Outils'), findsOneWidget);
        expect(find.text('Général'), findsOneWidget);
        expect(find.text('Broderie'), findsOneWidget);
        final context = tester.element(find.byType(Scaffold).first);
        expect(Localizations.localeOf(context).languageCode, 'fr');
        expect(MaterialLocalizations.of(context).cancelButtonLabel, 'Annuler');
        expect(platformLocalizations.ready, 'Prêt');

        await tester.tap(find.widgetWithText(FilledButton, 'Connecter'));
        await tester.pumpAndSettle();
        expect(find.text('Connexion à la machine'), findsOneWidget);
        expect(find.text('Port série'), findsOneWidget);
        expect(find.text('Fermer'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('unsupported OS languages fall back to English', (tester) async {
    tester.platformDispatcher.localesTestValue = [const Locale('de', 'DE')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await tester.pumpWidget(
      const ProviderScope(child: EmbroideryCommunicatorApp()),
    );
    await tester.pumpAndSettle();
    expect(find.widgetWithText(SubmenuButton, 'File'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Connect'), findsOneWidget);
    expect(platformLocalizations.ready, 'Ready');
  });

  testWidgets('uses a supported secondary OS language and reacts to changes', (
    tester,
  ) async {
    tester.platformDispatcher.localesTestValue = [
      const Locale('de'),
      const Locale('fr', 'CH'),
    ];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await tester.pumpWidget(
      const ProviderScope(child: EmbroideryCommunicatorApp()),
    );
    await tester.pumpAndSettle();
    expect(find.text('Général'), findsOneWidget);

    tester.platformDispatcher.localesTestValue = [const Locale('en', 'US')];
    await tester.pumpAndSettle();
    expect(find.text('General'), findsOneWidget);
    expect(find.text('Général'), findsNothing);
  });

  testWidgets('connection status messages follow the OS language', (
    tester,
  ) async {
    tester.platformDispatcher.localesTestValue = [const Locale('fr')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    final fake = FakeMachine();
    final container = ProviderContainer(
      overrides: [
        transportFactoryProvider.overrideWithValue(
          (port, {int baudRate = 19200}) => fake,
        ),
        protocolTimingProvider.overrideWithValue(ProtocolTiming.fast),
        controllerTimingProvider.overrideWithValue(ControllerTiming.fast),
      ],
    );
    addTearDown(container.dispose);
    await tester.runAsync(
      () => container.read(machineSessionProvider.notifier).connect('COM-TEST'),
    );
    expect(container.read(machineSessionProvider).message, 'Prêt');
    await tester.runAsync(
      () => container.read(machineSessionProvider.notifier).disconnect(),
    );
    expect(container.read(machineSessionProvider).message, 'Déconnecté');
  });

  testWidgets(
    'French viewer localizes actions and retains original pattern name',
    (tester) async {
      tester.platformDispatcher.localesTestValue = [const Locale('fr')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: ViewerScreen(
              pattern: ExpFileParser.parseFromBytes(
                Uint8List.fromList([3, 0, 0, 3]),
                'Original.exp',
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Original.exp'), findsOneWidget);
      expect(find.byTooltip('Enregistrer le motif'), findsOneWidget);
      expect(find.text('Points : 2'), findsOneWidget);
      expect(find.text('Dimensions : 0,0 × 0,3 mm'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'French firmware and memory tools fit and use translated controls',
    (tester) async {
      tester.platformDispatcher.localesTestValue = [const Locale('fr')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      for (final screen in [const FirmwareDialog(), const MemoryDumpScreen()]) {
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(body: screen),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('Machine à coudre'), findsOneWidget);
        expect(find.textContaining('Module de broderie'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
      expect(find.text('Lancer l’extraction'), findsOneWidget);
    },
  );

  testWidgets(
    'French file menu translates actions but never the pattern name',
    (tester) async {
      tester.platformDispatcher.localesTestValue = [const Locale('fr')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: EmbroideryFileTile(
              file: EmbroideryFile(fileName: 'Original', fileId: 7),
              onAction: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Original'), findsOneWidget);
      await tester.tap(find.byType(PopupMenuButton<FileAction>));
      await tester.pumpAndSettle();
      expect(find.text('Télécharger…'), findsOneWidget);
      expect(find.text('Afficher'), findsOneWidget);
      expect(find.text('Supprimer'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
