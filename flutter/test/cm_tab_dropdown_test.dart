import 'package:flutter/material.dart';
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

class _Binding extends Fake implements CapylinkImpl {
  @override
  bool isIncomingOnly({dynamic hint}) => false;

  @override
  bool isOutgoingOnly({dynamic hint}) => false;

  @override
  String translate(
          {required String name, required String locale, dynamic hint}) =>
      name;
}

void main() {
  testWidgets('CM dropdown displays hidden sessions without a close button',
      (tester) async {
    platformFFI.setBindingForTesting(_Binding());
    final controller = DesktopTabController(tabType: DesktopTabType.cm);
    for (final name in ['Alice', 'Bob', 'Carol']) {
      controller.state.value.tabs.add(TabInfo(
          key: name, label: name, closable: false, page: const SizedBox()));
    }
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(extensions: const [TabbarTheme.light]),
      home: Material(
        child: WindowActionPanel(
          isMainWindow: true,
          state: controller.state,
          tabController: controller,
          visibleTabKeys: ['Alice'].obs,
          showMinimize: false,
          showMaximize: false,
          showClose: false,
        ),
      ),
    ));

    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('2. Bob'), findsOneWidget);
    expect(find.text('1. Alice'), findsNothing);
    expect(find.byIcon(Icons.close), findsNothing);
    expect(find.text('3. Carol'), findsOneWidget);
    await tester.tap(find.text('2. Bob'));
    await tester.pumpAndSettle();
    expect(controller.state.value.selectedTabInfo.key, 'Bob');
    expect(find.text('2. Bob'), findsNothing);
    controller.remove(2);
    await tester.pump(const Duration(milliseconds: 150));
    expect(controller.state.value.selectedTabInfo.key, 'Bob');
  });
}
