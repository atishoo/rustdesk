import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:xterm/xterm.dart' show Terminal, TerminalStyle, TerminalTheme;

import '../../common.dart';
import '../../common/formatter/id_formatter.dart';
import '../../common/shared_state.dart' show ConnectionType;
import '../../consts.dart'
    show kCompactSessionWidth, kDesktopRemoteTabBarHeight, kWindowBorderWidth;
import '../../models/terminal_copy_shortcut.dart';
import '../../utils/platform_channel.dart';
import 'main_window.dart';
import 'menu.dart';

Widget sessionTitleBar(BuildContext context, Widget bar) {
  RdPlatformChannel.instance
      .alignWindowButtons(kDesktopRemoteTabBarHeight, top: kWindowBorderWidth);
  final palette = CapyLinkMenu(context);
  final theme = palette.theme;
  return Theme(
    data: theme.copyWith(
        hoverColor: palette.dark ? Colors.white10 : const Color(0xfff2f4f7),
        extensions: [
          ...theme.extensions.values,
          MyTheme.tabbar(context).copyWith(
            selectedTabBackgroundColor: palette.highlight,
            selectedTextColor: palette.accent,
            selectedTabIconColor: palette.accent,
            unSelectedTabIconColor:
                palette.dark ? Colors.white60 : Colors.black54,
            hoverColor: theme.hoverColor,
          ),
        ]),
    child: Material(
      color: theme.scaffoldBackgroundColor,
      child: SizedBox(height: kDesktopRemoteTabBarHeight, child: bar),
    ),
  );
}

Widget sessionTab(Widget tab) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 6),
      child: Material(
        color: Colors.transparent,
        borderRadius: capyButtonCorners,
        clipBehavior: Clip.antiAlias,
        child: tab,
      ),
    );

Widget sessionConnectionIcon(BuildContext context, Widget icon, double size,
    ConnectionType connection, String fingerprint) {
  final secure = connection.secure.value;
  final direct = connection.direct.value;
  final description = getConnectionText(secure == ConnectionType.strSecure,
      direct == ConnectionType.strDirect, connection.stream_type.value);
  if (fingerprint.isEmpty) {
    fingerprint = 'N/A';
  } else if (fingerprint.length > 40) {
    fingerprint =
        '${fingerprint.substring(0, 39)}\n${fingerprint.substring(40)}';
  }
  return Tooltip(
    message: '$description\n${translate('Fingerprint')}:\n$fingerprint',
    child: SizedBox(
      height: size + 4,
      child: Stack(alignment: Alignment.centerLeft, children: [
        icon,
        Positioned(
          right: 1,
          bottom: 0,
          child: Container(
            padding: const EdgeInsets.all(1),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: Theme.of(context).scaffoldBackgroundColor,
            ),
            child: SvgPicture.asset('assets/$secure$direct.svg',
                width: 11, height: 11),
          ),
        ),
      ]),
    ),
  );
}

Widget sessionTitleAction(
    BuildContext context, IconData icon, String label, VoidCallback onPressed) {
  if (MediaQuery.sizeOf(context).width < kCompactSessionWidth) {
    return capyIconButton(
        tooltip: translate(label), icon: icon, onPressed: onPressed);
  }
  final palette = CapyLinkMenu(context);
  return Padding(
    padding: const EdgeInsetsDirectional.only(start: 6),
    child: TextButton.icon(
      onPressed: onPressed,
      style: capyLinkStyle(
          palette.dark ? Colors.white70 : const Color(0xff525866),
          fontSize: 13),
      icon: Icon(icon, size: 18),
      label: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 128),
        child: Text(translate(label),
            maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
    ),
  );
}

const terminalStyle = TerminalStyle(fontSize: 14, height: 1.25);
const terminalTheme = TerminalTheme(
  background: Color(0xff141923),
  foreground: Color(0xffe2e8f2),
  cursor: Color(0xffa6ccff),
  selection: Color(0x805078b6),
  black: Color(0xff0a0e16),
  red: Color(0xffff8387),
  green: Color(0xff72d8aa),
  yellow: Color(0xfff4cb77),
  blue: Color(0xff83b7ff),
  magenta: Color(0xffc8a5fa),
  cyan: Color(0xff6ed5e1),
  white: Color(0xffd0d7e2),
  brightBlack: Color(0xff8391a9),
  brightRed: Color(0xffffa0a4),
  brightGreen: Color(0xff90eac1),
  brightYellow: Color(0xffffdd98),
  brightBlue: Color(0xffa6ccff),
  brightMagenta: Color(0xffd8beff),
  brightCyan: Color(0xff8be6ef),
  brightWhite: Colors.white,
  searchHitBackground: Color(0xffeac887),
  searchHitBackgroundCurrent: Color(0xffffa35c),
  searchHitForeground: Color(0xff141923),
);

Widget terminalStatus(Terminal terminal, String id, int terminalId) {
  return Container(
    height: 32,
    color: const Color(0xff202735),
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: DefaultTextStyle.merge(
      style: const TextStyle(fontSize: 12, color: Color(0xffbcc8dc)),
      child: Row(children: [
        const Icon(Icons.terminal_rounded, size: 16, color: Color(0xff93c0ff)),
        const SizedBox(width: 8),
        Text('${translate('Terminal')} #$terminalId'),
        const VerticalDivider(
            width: 24, indent: 10, endIndent: 10, color: Colors.white24),
        Expanded(
            child: Text(formatID(id.split('?').first),
                maxLines: 1, overflow: TextOverflow.ellipsis)),
        const SizedBox(width: 12),
        Text('${terminal.viewWidth} × ${terminal.viewHeight}'),
      ]),
    ),
  );
}

ButtonStyle sessionToolButton({CapyLinkMenu? secondary}) =>
    FilledButton.styleFrom(
      backgroundColor: secondary == null
          ? MyTheme.accent
          : secondary.dark
              ? Colors.white12
              : const Color(0xfff0f1f3),
      foregroundColor:
          secondary != null && !secondary.dark ? Colors.black87 : Colors.white,
      minimumSize: const Size(0, 36),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      shape: const RoundedRectangleBorder(borderRadius: capyButtonCorners),
    );

Widget terminalClipboardNotice(
  BuildContext context,
  TerminalClipboardNoticeRequest<Object?> request, {
  required VoidCallback? onDecline,
  required VoidCallback? onAccept,
}) {
  final palette = CapyLinkMenu(context);
  return Padding(
    padding: const EdgeInsets.all(16),
    child: SizedBox(
      width: 404,
      child: Material(
        color: palette.surface.color,
        elevation: 8,
        shadowColor: Colors.black38,
        shape: palette.shape,
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              Icon(Icons.content_paste_rounded,
                  color: palette.accent, size: 20),
              const SizedBox(width: 10),
              Expanded(
                  child: Text(translate('Terminal clipboard access'),
                      style: const TextStyle(
                          fontSize: 16, fontWeight: FontWeight.w600))),
            ]),
            const SizedBox(height: 12),
            Text(
                translate(request.persistAllowed
                    ? kTerminalClipboardNoticeMessageKey
                    : 'A terminal application wants to copy text to your clipboard.'),
                style: TextStyle(
                    height: 1.6,
                    fontSize: 14,
                    color: palette.dark
                        ? Colors.white70
                        : const Color(0xff525866))),
            const SizedBox(height: 18),
            Row(children: [
              Expanded(
                  child: FilledButton(
                      style: sessionToolButton(secondary: palette),
                      onPressed: onDecline,
                      child: Text(translate(request.negativeActionKey)))),
              const SizedBox(width: 12),
              Expanded(
                  child: FilledButton(
                      style: sessionToolButton(),
                      onPressed: onAccept,
                      child: Text(translate(request.actionKey)))),
            ]),
          ]),
        ),
      ),
    ),
  );
}

IconData tunnelIcon(bool rdp, {bool selected = false}) {
  if (!rdp) return Icons.compare_arrows_rounded;
  return selected
      ? Icons.desktop_windows_rounded
      : Icons.desktop_windows_outlined;
}

Widget rdpHeader(CapyLinkMenu palette, String id) {
  final muted = palette.dark ? Colors.white60 : const Color(0xff677283);
  final green =
      palette.dark ? const Color(0xff56d7ad) : const Color(0xff00875a);
  return Row(children: [
    Container(
      height: 44,
      width: 44,
      decoration: BoxDecoration(
          color: palette.highlight, borderRadius: BorderRadius.circular(8)),
      child: Icon(tunnelIcon(true), size: 26, color: palette.accent),
    ),
    const SizedBox(width: 14),
    Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Text('RDP',
          style: TextStyle(fontWeight: FontWeight.w600, fontSize: 19)),
      const SizedBox(height: 3),
      Text(formatID(id.split('?').first),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: muted, fontSize: 13)),
    ])),
    Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
      Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.circle, size: 8, color: green),
        const SizedBox(width: 7),
        Flexible(
            child: Text(translate('Listening ...'),
                textAlign: TextAlign.end,
                style: TextStyle(
                    color: green, fontSize: 14, fontWeight: FontWeight.w500))),
      ]),
      const SizedBox(height: 3),
      Text(translate('not_close_tcp_tip'),
          textAlign: TextAlign.end,
          style: TextStyle(color: muted, fontSize: 12)),
    ])),
  ]);
}

Widget rdpRow({
  required Widget local,
  required Widget host,
  required Widget remote,
  bool heading = false,
}) {
  return Row(children: [
    Expanded(flex: 4, child: local),
    SizedBox(
        width: 44,
        child: heading
            ? null
            : const Icon(Icons.arrow_forward_rounded,
                size: 18, color: Color(0xff8b95a5))),
    Expanded(flex: 4, child: host),
    const SizedBox(width: 16),
    Expanded(flex: 3, child: remote),
  ]);
}
