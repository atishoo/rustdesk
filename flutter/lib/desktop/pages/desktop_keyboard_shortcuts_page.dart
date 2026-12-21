import 'package:flutter/material.dart';

import '../../common.dart';
import '../../common/widgets/keyboard_shortcuts/page_body.dart';
import '../capylink_ui/detail_page.dart';
import '../capylink_ui/main_window.dart';
import '../capylink_ui/menu.dart';

/// Desktop keeps the master toggles in General and opens this in its right pane.
class DesktopKeyboardShortcutsPage extends StatefulWidget {
  final VoidCallback? onBack;
  const DesktopKeyboardShortcutsPage({super.key, this.onBack});

  @override
  State<DesktopKeyboardShortcutsPage> createState() =>
      _DesktopKeyboardShortcutsPageState();
}

class _DesktopKeyboardShortcutsPageState
    extends State<DesktopKeyboardShortcutsPage> {
  final GlobalKey<KeyboardShortcutsPageBodyState> _bodyKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final title = translate('Keyboard shortcuts');
    final body = KeyboardShortcutsPageBody(
      key: _bodyKey,
      compact: true,
      showMasterToggles: false,
    );
    final back = widget.onBack;
    final reset = TextButton.icon(
      style: capyLinkStyle(
        back == null
            ? AppBarTheme.of(context).titleTextStyle?.color ?? Colors.white
            : CapyLinkMenu(context).accent,
        padding: const EdgeInsetsDirectional.only(start: 10),
      ),
      onPressed: () => _bodyKey.currentState?.resetToDefaultsWithConfirm(),
      icon: const Icon(Icons.restore_rounded, size: 18),
      label: Text(translate('Reset to defaults')),
    );

    if (back == null) {
      return Scaffold(
        appBar: AppBar(title: Text(title), actions: [reset]),
        body: body,
      );
    }
    return CallbackShortcuts(
      bindings: capyBackShortcuts(back),
      child: FocusScope(
        autofocus: true,
        child: Column(children: [
          Padding(
            padding: capyScrollPadding,
            child: CapyLinkPageTitle(title, onBack: back, action: reset),
          ),
          Expanded(child: body),
        ]),
      ),
    );
  }
}
