import 'dart:typed_data';

import 'package:embroidery_communicator/app.dart';
import 'package:embroidery_communicator/domain/exp/exp_parser.dart';
import 'package:embroidery_communicator/l10n/app_localizations.dart';
import 'package:embroidery_communicator/l10n/platform_localizations.dart';
import 'package:embroidery_communicator/protocol/machine_controller.dart';
import 'package:embroidery_communicator/protocol/protocol_timing.dart';
import 'package:embroidery_communicator/state/api_server.dart';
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
  for (final language in [
    (
      code: 'de',
      name: 'Deutsch',
      file: 'Datei',
      settings: 'Einstellungen',
      regions: ['DE', 'AT'],
      savedOne: '1 Byte gespeichert',
      savedTwo: '2 Bytes gespeichert',
      progress: [
        'Firmware wird heruntergeladen',
        'Firmware wird hochgeladen',
        'Firmware wird überprüft',
        'Firmware-Aktion wird ausgeführt',
      ],
    ),
    (
      code: 'it',
      name: 'Italiano',
      file: 'File',
      settings: 'Impostazioni',
      regions: ['IT', 'CH'],
      savedOne: 'Salvato 1 byte',
      savedTwo: 'Salvati 2 byte',
      progress: [
        'Download del firmware in corso',
        'Caricamento del firmware in corso',
        'Verifica del firmware in corso',
        'Operazione sul firmware in corso',
      ],
    ),
    (
      code: 'zh',
      name: '简体中文',
      file: '文件',
      settings: '设置',
      regions: ['CN', 'SG'],
      savedOne: '已保存 1 字节',
      savedTwo: '已保存 2 字节',
      progress: ['正在下载固件', '正在上传固件', '正在校验固件', '正在进行固件操作'],
    ),
    (
      code: 'ja',
      name: '日本語',
      file: 'ファイル',
      settings: '設定',
      regions: ['JP'],
      savedOne: '1 バイトを保存しました',
      savedTwo: '2 バイトを保存しました',
      progress: [
        'ファームウェアをダウンロード中',
        'ファームウェアをアップロード中',
        'ファームウェアを検証中',
        'ファームウェアの操作を実行中',
      ],
    ),
  ]) {
    final locale = Locale(language.code);
    final l10n = lookupAppLocalizations(locale);

    testWidgets(
      'Settings selects ${language.name} and restores it after restart',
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
        await tester.tap(find.byType(DropdownButton<String>));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text(language.name).last);
        await tester.tap(find.text(language.name).last);
        await tester.pumpAndSettle();
        expect(find.text(language.settings), findsOneWidget);
        expect(
          find.widgetWithText(SubmenuButton, language.file),
          findsOneWidget,
        );
        expect(prefs.getString('language'), language.code);
        final container = ProviderScope.containerOf(
          tester.element(find.byType(EmbroideryCommunicatorApp)),
        );
        await tester.runAsync(
          () => container.read(machineSessionProvider.notifier).disconnect(),
        );
        expect(
          container.read(machineSessionProvider).message,
          l10n.disconnected,
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await prefs.reload();
        await tester.pumpWidget(app());
        await tester.pumpAndSettle();
        expect(
          find.widgetWithText(SubmenuButton, language.file),
          findsOneWidget,
        );
        await tester.tap(find.widgetWithText(SubmenuButton, language.file));
        await tester.pumpAndSettle();
        await tester.tap(find.text(l10n.settingsMenu));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<DropdownButton<String>>(
                find.byType(DropdownButton<String>),
              )
              .value,
          language.code,
        );

        await tester.tap(find.byType(DropdownButton<String>));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text(l10n.systemLanguage).last);
        await tester.tap(find.text(l10n.systemLanguage).last);
        await tester.pumpAndSettle();
        expect(prefs.containsKey('language'), isFalse);
        expect(find.text('Settings'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    for (final region in language.regions) {
      testWidgets(
        '${language.code} $region OS locale localizes menus and connection dialog',
        (tester) async {
          tester.platformDispatcher.localesTestValue = [
            Locale(language.code, region),
          ];
          addTearDown(tester.platformDispatcher.clearLocalesTestValue);
          await tester.pumpWidget(
            ProviderScope(
              overrides: [portDiscoveryProvider.overrideWithValue(_Ports())],
              child: const EmbroideryCommunicatorApp(),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            find.widgetWithText(SubmenuButton, language.file),
            findsOneWidget,
          );
          final context = tester.element(find.byType(Scaffold).first);
          expect(Localizations.localeOf(context).languageCode, language.code);
          expect(
            MaterialLocalizations.of(context).cancelButtonLabel,
            l10n.cancel,
          );
          expect(platformLocalizations.ready, l10n.ready);
          await tester.tap(find.widgetWithText(FilledButton, l10n.connect));
          await tester.pumpAndSettle();
          expect(find.text(l10n.connectMachine), findsOneWidget);
          expect(find.text(l10n.serialPort), findsOneWidget);
          expect(find.text(l10n.close), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }

    test('${language.code} messages handle counts and preserve raw data', () {
      expect(l10n.toolsSavedBytes(1), language.savedOne);
      expect(l10n.toolsSavedBytes(2), language.savedTwo);
      expect(l10n.toolsSavedBytes(0), contains('0'));
      expect(
        [
          'download',
          'upload',
          'verify',
          'unknown',
        ].map(l10n.firmwareOperationProgress),
        language.progress,
      );
      expect(
        l10n.dialogsSavedSnapshot(2, 'Original.BE'),
        contains('Original.BE'),
      );
      expect(l10n.deleteFileQuestion('Original.exp'), contains('Original.exp'));
      expect(l10n.dialogsFirmwareError('N: timeout'), endsWith('N: timeout'));
    });

    testWidgets(
      '${language.code} firmware and memory tools fit translated controls',
      (tester) async {
        tester.platformDispatcher.localesTestValue = [locale];
        addTearDown(tester.platformDispatcher.clearLocalesTestValue);
        for (final screen in [
          const FirmwareDialog(),
          const MemoryDumpScreen(),
        ]) {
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
          expect(find.text(l10n.sewingMachine), findsOneWidget);
          expect(find.text(l10n.embroideryModule), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
        expect(find.text(l10n.toolsStartDump), findsOneWidget);
      },
    );
  }

  testWidgets('explicit Simplified Chinese script resolves to Chinese', (
    tester,
  ) async {
    tester.platformDispatcher.localesTestValue = [
      const Locale.fromSubtags(
        languageCode: 'zh',
        scriptCode: 'Hans',
        countryCode: 'CN',
      ),
    ];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await tester.pumpWidget(
      const ProviderScope(child: EmbroideryCommunicatorApp()),
    );
    await tester.pumpAndSettle();
    expect(find.widgetWithText(SubmenuButton, '文件'), findsOneWidget);
    expect(platformLocalizations.ready, '就绪');
    expect(tester.takeException(), isNull);
  });

  testWidgets('Settings selects Spanish and restores it after restart', (
    tester,
  ) async {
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
    await tester.tap(find.byType(DropdownButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Español').last);
    await tester.pumpAndSettle();
    expect(find.text('Configuración'), findsOneWidget);
    expect(find.text('Cerrar'), findsOneWidget);
    expect(find.widgetWithText(SubmenuButton, 'Archivo'), findsOneWidget);
    expect(prefs.getString('language'), 'es');
    final container = ProviderScope.containerOf(
      tester.element(find.byType(EmbroideryCommunicatorApp)),
    );
    await tester.runAsync(
      () => container.read(machineSessionProvider.notifier).disconnect(),
    );
    expect(container.read(machineSessionProvider).message, 'Desconectado');

    await tester.pumpWidget(const SizedBox.shrink());
    await prefs.reload();
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(find.widgetWithText(SubmenuButton, 'Archivo'), findsOneWidget);
    await tester.tap(find.widgetWithText(SubmenuButton, 'Archivo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Configuración…'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
          .value,
      'es',
    );

    await tester.tap(find.byType(DropdownButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Idioma del sistema').last);
    await tester.pumpAndSettle();
    expect(prefs.containsKey('language'), isFalse);
    expect(find.text('Settings'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final region in ['ES', 'MX']) {
    testWidgets(
      'Spanish $region OS locale localizes menus and connection dialog',
      (tester) async {
        tester.platformDispatcher.localesTestValue = [Locale('es', region)];
        addTearDown(tester.platformDispatcher.clearLocalesTestValue);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [portDiscoveryProvider.overrideWithValue(_Ports())],
            child: const EmbroideryCommunicatorApp(),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.widgetWithText(SubmenuButton, 'Archivo'), findsOneWidget);
        expect(
          find.widgetWithText(SubmenuButton, 'Herramientas'),
          findsOneWidget,
        );
        expect(find.text('Bordado'), findsOneWidget);
        final context = tester.element(find.byType(Scaffold).first);
        expect(Localizations.localeOf(context).languageCode, 'es');
        expect(MaterialLocalizations.of(context).cancelButtonLabel, 'Cancelar');
        expect(platformLocalizations.ready, 'Listo');

        await tester.tap(find.widgetWithText(FilledButton, 'Conectar'));
        await tester.pumpAndSettle();
        expect(find.text('Conectar a la máquina'), findsOneWidget);
        expect(find.text('Puerto serie'), findsOneWidget);
        expect(find.text('Cerrar'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  test('Spanish messages preserve placeholders and resolve ICU branches', () {
    final l10n = lookupAppLocalizations(const Locale('es'));
    expect(l10n.toolsSavedBytes(1), 'Se guardó 1 byte');
    expect(l10n.toolsSavedBytes(0), 'Se guardaron 0 bytes');
    expect(l10n.toolsSavedBytes(2), 'Se guardaron 2 bytes');
    expect(
      l10n.firmwareOperationProgress('verify'),
      'Verificación de firmware en curso',
    );
    expect(
      l10n.firmwareOperationProgress('unknown'),
      'Operación de firmware en curso',
    );
    expect(
      l10n.dialogsSavedSnapshot(2, 'Original.BE'),
      'Se guardó la instantánea del firmware (2 bytes) en Original.BE',
    );
    expect(l10n.dialogsFirmwareError('N: timeout'), endsWith('N: timeout'));
  });

  testWidgets(
    'Settings toggles the API and shows its address or startup error',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      var startupFails = false;
      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          embeddedApiServerProvider.overrideWith((ref) async {
            if (!ref.watch(apiServerEnabledProvider)) return null;
            if (startupFails) throw StateError('Address already in use');
            return Uri.parse('http://127.0.0.1:8090');
          }),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const EmbroideryCommunicatorApp(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(SubmenuButton, 'File'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Settings…'));
      await tester.pumpAndSettle();
      final toggle = find.widgetWithText(
        SwitchListTile,
        'Enable local API server',
      );
      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(prefs.getBool('api_server_enabled'), isTrue);
      expect(find.text('Listening at http://127.0.0.1:8090'), findsOneWidget);
      startupFails = true;
      container.invalidate(embeddedApiServerProvider);
      await tester.pumpAndSettle();
      expect(container.read(embeddedApiServerProvider).hasError, isTrue);
      expect(find.textContaining('API server error:'), findsOneWidget);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(prefs.getBool('api_server_enabled'), isFalse);
      expect(find.textContaining('API server error:'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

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
      SharedPreferences.setMockInitialValues({'language': 'pt'});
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
    tester.platformDispatcher.localesTestValue = [const Locale('pt', 'BR')];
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
      const Locale('pt'),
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
