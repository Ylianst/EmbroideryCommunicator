import 'package:embroidery_communicator/app.dart';
import 'package:embroidery_communicator/state/port_providers.dart';
import 'package:embroidery_communicator/state/preferences.dart';
import 'package:embroidery_communicator/transport/port_discovery.dart';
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

void main() {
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
