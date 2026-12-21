import 'dart:math' show max;

import 'package:flutter/material.dart';

import '../../common.dart';
import '../../common/formatter/id_formatter.dart';
import '../../models/model.dart' show ConnType;
import '../widgets/material_mod_popup_menu.dart' as mod_menu;
import '../widgets/popup_menu.dart';
import 'detail_page.dart';
import 'main_window.dart';

/// The same popup surface and buttons are used by the connection and device menus.
class CapyLinkMenu {
  final BuildContext context;
  final double width;
  final ThemeData theme;
  final IconData? switchIcon;

  CapyLinkMenu(this.context, {this.width = 176, this.switchIcon})
      : theme = Theme.of(context);

  bool get dark => theme.brightness == Brightness.dark;
  Color get border => dark ? const Color(0xff41434b) : const Color(0xffe7e9ed);
  Color get accent => dark ? const Color(0xff78b4ff) : MyTheme.accent;
  Color get danger => dark ? const Color(0xffff8585) : const Color(0xffd54941);
  Color get highlight => MyTheme.accent.withAlpha(dark ? 48 : 22);

  Color get inputBorder =>
      dark ? const Color(0xff595b63) : const Color(0xffc9cdd4);

  // Flutter 3.24 supports icon constraints on InputDecoration only.
  static const inputIconConstraints =
      BoxConstraints.tightFor(width: 38, height: 38);

  ThemeData get inputTheme {
    final outline = OutlineInputBorder(
      borderRadius: capyButtonCorners,
      borderSide: BorderSide(color: inputBorder),
    );
    final invalid = outline.copyWith(
        borderSide: BorderSide(color: theme.colorScheme.error));
    return theme.copyWith(
        inputDecorationTheme: theme.inputDecorationTheme.copyWith(
      filled: false,
      isDense: true,
      floatingLabelBehavior: FloatingLabelBehavior.never,
      prefixIconColor: dark ? Colors.white60 : const Color(0xff677283),
      suffixIconColor: dark ? Colors.white60 : const Color(0xff677283),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      border: outline,
      enabledBorder: outline,
      errorBorder: invalid,
      focusedErrorBorder: invalid,
      disabledBorder: outline.copyWith(borderSide: BorderSide(color: border)),
      focusedBorder: outline.copyWith(borderSide: BorderSide(color: accent)),
      hintStyle: TextStyle(
          color: dark ? Colors.white54 : Colors.black45, fontSize: 14),
    ));
  }

  RoundedRectangleBorder get shape => RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(6),
        side: BorderSide(color: border),
      );

  PopupMenuThemeData get surface => PopupMenuThemeData(
        color: dark ? const Color(0xff24252b) : Colors.white,
        elevation: 4,
        shape: shape,
      );

  // Fit the entire track in the 6px inset around desktop menu items.
  ScrollbarThemeData get compactScrollbar => theme.scrollbarTheme.copyWith(
        thickness: const WidgetStatePropertyAll(4.0),
        crossAxisMargin: 1,
      );

  Widget wrap(Widget menu) => PopupMenuTheme(
        data: surface,
        child: DividerTheme(
          data: DividerThemeData(color: border, indent: 12, endIndent: 12),
          child: ScrollbarTheme(data: compactScrollbar, child: menu),
        ),
      );

  MenuConfig config({bool opensLeft = true}) {
    final style = TextButton.styleFrom(
      shape: const RoundedRectangleBorder(borderRadius: capyButtonCorners),
      minimumSize: const Size(0, 34),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      visualDensity: VisualDensity.standard,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      textStyle: theme.textTheme.bodyMedium?.copyWith(fontSize: 14),
      foregroundColor: dark ? Colors.white : Colors.black87,
      overlayColor: theme.colorScheme.onSurface,
    );
    return MenuConfig(
      commonColor: MyTheme.accent,
      height: 36,
      dividerHeight: 10,
      switchBuilder: (text, value, onChanged) => Row(children: [
        Expanded(
            child: switchIcon == null
                ? Text(text)
                : capyMenuLabel(switchIcon!, text)),
        const SizedBox(width: 8),
        SizedBox(
            width: 36,
            height: 22,
            child: OverflowBox(
                maxWidth: 60,
                maxHeight: 48,
                child: CapyLinkSwitch(value: value, onChanged: onChanged))),
      ]),
      buttonBuilder: (label, onPressed, {submenuOpen}) => Container(
        width: width,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
        child: TextButton(
          onPressed: onPressed,
          style: submenuOpen == true
              ? style.copyWith(
                  foregroundColor: WidgetStatePropertyAll(accent),
                  backgroundColor: WidgetStatePropertyAll(highlight),
                  overlayColor:
                      const WidgetStatePropertyAll(Colors.transparent),
                )
              : style,
          child: submenuOpen == null
              ? label
              : Row(children: [
                  if (opensLeft) ...[
                    const Icon(Icons.chevron_left_rounded, size: 18),
                    const SizedBox(width: 10),
                  ],
                  Expanded(child: label),
                  if (!opensLeft)
                    const Icon(Icons.chevron_right_rounded, size: 18),
                ]),
        ),
      ),
    );
  }

  Widget attached(List<MenuEntryBase<String>> entries) {
    final layout = config();
    return wrap(mod_menu.PopupMenu<String>(
      constraints: BoxConstraints.tightFor(width: width),
      items: entries.expand((e) => e.build(context, layout)).toList(),
    ));
  }

  Future<String?> show(List<MenuEntryBase<String>> entries,
      {RelativeRect? position, bool keepAnchorClear = false}) {
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    double bottomInset = 0;
    BoxConstraints? constraints;
    if (position == null) {
      final button = context.findRenderObject() as RenderBox;
      final end = button.localToGlobal(button.size.bottomRight(Offset.zero),
          ancestor: overlay);
      position = RelativeRect.fromSize(
          Rect.fromLTWH(end.dx - width, end.dy + 6, width, 0), overlay.size);
      if (keepAnchorClear) {
        final padding = MediaQuery.of(context).padding;
        final above = end.dy - button.size.height - 6;
        final below = position.bottom - padding.bottom;
        if (above - padding.top > below) {
          // In the compact approval window the actions sit at the bottom.
          bottomInset = overlay.size.height - padding.bottom - above;
        } else {
          constraints = BoxConstraints(maxHeight: max(0.0, below - 8));
        }
      }
    } else {
      // Keep the pointer outside the new menu, even when it must move up.
      bottomInset = 8;
      final point = overlay.globalToLocal(Offset(position.left, position.top));
      final left = point.dx + width + 16 > overlay.size.width
          ? point.dx - width - 8
          : point.dx + 8;
      position = RelativeRect.fromSize(
          Rect.fromLTWH(left, point.dy, width, 0), overlay.size);
    }
    final layout =
        config(opensLeft: position.left + width * 2 > overlay.size.width);
    return mod_menu.showMenu<String>(
      context: context,
      position: position,
      constraints: constraints,
      menuWrapper: (child) => bottomInset > 0
          ? Padding(
              padding: EdgeInsets.only(bottom: bottomInset), child: wrap(child))
          : wrap(child),
      items: entries.expand((e) => e.build(context, layout)).toList(),
    );
  }
}

Widget connectionMenuLabel(ConnType type,
    {bool admin = false, String? id, TextStyle? style}) {
  final (icon, key) = switch (type) {
    ConnType.defaultConn => (Icons.desktop_windows_outlined, 'Connect'),
    ConnType.fileTransfer => (Icons.folder_open_rounded, 'Transfer file'),
    ConnType.viewCamera => (Icons.videocam_outlined, 'View camera'),
    ConnType.terminal when admin => (
        Icons.admin_panel_settings_outlined,
        'Terminal (Run as administrator)'
      ),
    ConnType.terminal => (Icons.terminal_rounded, 'Terminal'),
    ConnType.portForward => (Icons.swap_horiz_rounded, 'TCP tunneling'),
    ConnType.rdp => (Icons.computer_outlined, 'RDP'),
  };
  final title = id == null
      ? translate(key)
      : '${translate(key)} ${isDesktop ? formatID(id) : id}';
  return capyMenuLabel(icon, title,
      beta: type == ConnType.terminal, style: style);
}

Widget capyMenuLabel(IconData icon, String title,
    {bool beta = false,
    bool danger = false,
    bool selected = false,
    TextStyle? style}) {
  if (!isDesktop) return Text(beta ? '$title (beta)' : title, style: style);
  return Builder(builder: (context) {
    final menu = CapyLinkMenu(context);
    final dark = menu.dark;
    final accent = menu.accent;
    final color = danger
        ? menu.danger
        : selected
            ? accent
            : null;
    return Row(children: [
      Icon(icon,
          size: 18, color: color ?? (dark ? Colors.white70 : Colors.black54)),
      const SizedBox(width: 10),
      Flexible(
          fit: selected ? FlexFit.tight : FlexFit.loose,
          child: Text(title, style: TextStyle(color: color))),
      if (beta) ...[
        const SizedBox(width: 6),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
          decoration: BoxDecoration(
              color: menu.highlight, borderRadius: capyButtonCorners),
          child: Text('Beta', style: TextStyle(color: accent, fontSize: 11)),
        ),
      ],
      if (selected) ...[
        const SizedBox(width: 6),
        Icon(Icons.check_rounded, color: accent, size: 18),
      ],
    ]);
  });
}
