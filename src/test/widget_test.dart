import 'dart:typed_data';

import 'package:embroidery_communicator/app.dart';
import 'package:embroidery_communicator/domain/models/embroidery_file.dart';
import 'package:embroidery_communicator/domain/models/enums.dart' as machine;
import 'package:embroidery_communicator/domain/models/firmware_info.dart';
import 'package:embroidery_communicator/state/port_providers.dart';
import 'package:embroidery_communicator/state/preferences.dart';
import 'package:embroidery_communicator/state/session.dart';
import 'package:embroidery_communicator/transport/port_discovery.dart';
import 'package:embroidery_communicator/ui/widgets/app_menu.dart';
import 'package:embroidery_communicator/ui/widgets/preview_thumbnail.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Fake discovery so the widget test does not depend on native serial support.
class _FakePortDiscovery implements PortDiscovery {
  @override
  List<String> listPorts() => const ['COM-TEST'];

  @override
  Stream<List<String>> watch({Duration interval = const Duration(seconds: 1)}) =>
      const Stream<List<String>>.empty();

  @override
  Future<bool> requestPort() async => false;

  @override
  void dispose() {}
}

class _LoadingSession extends MachineSessionNotifier {
  @override
  MachineSessionState build() => MachineSessionState(
    status: machine.ConnectionState.connected,
    busy: true,
    module: FirmwareInfo(mode: machine.SessionMode.embroideryModule),
  );

  void publish(MachineSessionState value) => state = value;
}

void main() {
  testWidgets('file updates leave menus and machine-information tabs unchanged', (
    tester,
  ) async {
    final notifier = _LoadingSession();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [machineSessionProvider.overrideWith(() => notifier)],
        child: const EmbroideryCommunicatorApp(),
      ),
    );
    await tester.pump();
    final context = tester.element(find.byType(EmbroideryCommunicatorApp));
    final container = ProviderScope.containerOf(context);

    await tester.tap(find.widgetWithText(Tab, 'Embroidery'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final menu = tester.widget<AppMenuBar>(find.byType(AppMenuBar));
    final tabs = tester.widget<TabBar>(find.byType(TabBar));
    final file = EmbroideryFile(fileId: 1, fileName: 'Incoming pattern');

    notifier.publish(
      container.read(machineSessionProvider).copyWith(moduleFiles: [file]),
    );
    await tester.pump();
    expect(find.text('Incoming pattern'), findsOneWidget);
    expect(identical(tester.widget(find.byType(AppMenuBar)), menu), isTrue);
    expect(identical(tester.widget(find.byType(TabBar)), tabs), isTrue);

    file.previewImageData = Uint8List(558)..[0] = 0xff;
    notifier.publish(
      container.read(machineSessionProvider).copyWith(moduleFiles: [file]),
    );
    await tester.pump();
    expect(
      tester.widget<PreviewThumbnail>(find.byType(PreviewThumbnail)).data,
      same(file.previewImageData),
    );
    expect(identical(tester.widget(find.byType(AppMenuBar)), menu), isTrue);
    expect(identical(tester.widget(find.byType(TabBar)), tabs), isTrue);

    notifier.publish(
      container.read(machineSessionProvider).copyWith(busy: false, message: 'Ready'),
    );
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.text('Ready'), findsOneWidget);
    expect(
      tester.widget<OutlinedButton>(
        find.widgetWithText(OutlinedButton, 'Disconnect'),
      ).onPressed,
      isNotNull,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('baud menu offers all rates and selects 115200', (tester) async {
    await tester.pumpWidget(
      const ProviderScope(child: EmbroideryCommunicatorApp()),
    );
    await tester.pump();
    await tester.tap(find.widgetWithText(SubmenuButton, 'Tools'));
    await tester.pumpAndSettle();
    await tester.tap(find.byWidgetPredicate(
      (widget) => widget is SubmenuButton &&
          widget.child is Text &&
          (widget.child as Text).data == 'Baud Rate',
    ));
    await tester.pumpAndSettle();
    for (final label in ["Don't change", '19200', '57600', '115200']) {
      expect(find.widgetWithText(MenuItemButton, label), findsOneWidget);
    }
    await tester.tap(find.widgetWithText(MenuItemButton, '115200'));
    await tester.pumpAndSettle();
    final context = tester.element(find.byType(EmbroideryCommunicatorApp));
    expect(
      ProviderScope.containerOf(context).read(preferredBaudRateProvider),
      115200,
    );
  });

  testWidgets('connect dialog lists available ports', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          portDiscoveryProvider.overrideWithValue(_FakePortDiscovery()),
        ],
        child: const EmbroideryCommunicatorApp(),
      ),
    );
    await tester.pump();

    // While disconnected the app bar shows the product name and a Connect action.
    expect(find.text('Embroidery Communicator'), findsWidgets);
    expect(find.widgetWithText(FilledButton, 'Connect'), findsOneWidget);

    // Opening the connect dialog reveals the serial port picker.
    await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
    await tester.pump(); // build the dialog
    await tester.pump(const Duration(milliseconds: 300)); // ports stream + anim

    expect(find.text('Connect to machine'), findsOneWidget);
    expect(find.byType(DropdownButtonFormField<String>), findsOneWidget);
  });
}
