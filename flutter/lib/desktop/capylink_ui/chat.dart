import 'package:dash_chat_2/dash_chat_2.dart';
import 'package:flutter/material.dart';

import '../../common.dart';
import '../../utils/platform_channel.dart';
import '../widgets/tabbar_widget.dart';
import 'main_window.dart';

class FloatingChatFrame extends StatelessWidget {
  final Widget child;
  const FloatingChatFrame({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final radius = BorderRadius.circular(12);
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: [
          BoxShadow(
            color: dark ? Colors.black54 : const Color(0x330c2448),
            blurRadius: 24,
            offset: const Offset(0, 8),
          ),
          const BoxShadow(color: Color(0x160c2448), blurRadius: 5),
        ],
      ),
      foregroundDecoration: BoxDecoration(
        borderRadius: radius,
        border:
            Border.all(color: dark ? Colors.white12 : const Color(0x160c2448)),
      ),
      child: child,
    );
  }
}

class DesktopChatHeader extends StatelessWidget {
  final String title;
  final String? subtitle;
  final VoidCallback onClose;
  final bool focused;
  const DesktopChatHeader({
    super.key,
    required this.title,
    this.subtitle,
    required this.onClose,
    this.focused = true,
  });

  @override
  Widget build(BuildContext context) {
    final popup = desktopType == DesktopType.cm;
    final height = popup ? 44.0 : kToolbarHeight;
    if (popup) RdPlatformChannel.instance.alignWindowButtons(height);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final ink = dark ? Colors.white : const Color(0xff0a213e);
    return Material(
      color: localPaneColor(context),
      child: Ink(
        height: height,
        decoration: BoxDecoration(
          gradient: popup
              ? null
              : LinearGradient(colors: [
                  localPaneColor(context),
                  dark ? const Color(0xff1e344e) : const Color(0xffe4f4ff),
                ]),
        ),
        child: Row(children: [
          if (popup) ...[
            SizedBox(width: isMacOS ? 78 : 12),
            Icon(Icons.chat_bubble_outline_rounded,
                size: 18,
                color: dark ? const Color(0xff75b8ff) : MyTheme.accent),
            const SizedBox(width: 8),
          ] else ...[
            SizedBox(
              width: 65,
              child: Stack(children: [
                Positioned(
                    left: 5,
                    top: 2,
                    width: 94,
                    child: Image.asset('assets/capylink-icon.png',
                        excludeFromSemantics: true)),
              ]),
            ),
            const SizedBox(width: 10),
          ],
          Expanded(
              child: Opacity(
            opacity: focused ? 1 : .55,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Tooltip(
                    message: title,
                    child: Text(title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: popup ? 15 : 16,
                            fontWeight: FontWeight.w600,
                            color: ink))),
                if (subtitle != null) ...[
                  const SizedBox(height: 2),
                  Tooltip(
                    message: subtitle!,
                    child: Text(subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style:
                            TextStyle(fontSize: 12, color: ink.withAlpha(178))),
                  ),
                ],
              ],
            ),
          )),
          ActionIcon(
              message: 'Close',
              icon: IconFont.close,
              onTap: onClose,
              isClose: true,
              boxSize: 32),
          SizedBox(width: popup ? 4 : 8),
        ]),
      ),
    );
  }
}

MessageListOptions floatingChatDates(ThemeData theme) => MessageListOptions(
      separatorFrequency: SeparatorFrequency.hours,
      dateSeparatorBuilder: (time) => DefaultDateSeparator(
        date: time,
        padding: const EdgeInsets.symmetric(vertical: 10),
        textStyle: TextStyle(
            fontSize: 11,
            color: theme.brightness == Brightness.dark
                ? Colors.white60
                : const Color(0xff67788f)),
      ),
    );

BoxDecoration floatingChatBubble(ThemeData theme, bool own) {
  final dark = theme.brightness == Brightness.dark;
  const round = Radius.circular(10);
  const corner = Radius.circular(3);
  return BoxDecoration(
    color: own
        ? MyTheme.accent
        : dark
            ? const Color(0xff2a394d)
            : Colors.white,
    borderRadius: BorderRadius.only(
      topLeft: round,
      topRight: round,
      bottomLeft: own ? round : corner,
      bottomRight: own ? corner : round,
    ),
    boxShadow: const [
      BoxShadow(color: Color(0x0f0a213e), blurRadius: 4, offset: Offset(0, 1)),
    ],
  );
}

BoxDecoration desktopChatComposer(ThemeData theme) {
  final dark = theme.brightness == Brightness.dark;
  return BoxDecoration(
    color: dark ? const Color(0xff222e40) : Colors.white,
    borderRadius: BorderRadius.circular(21),
    border: Border.all(
        color: dark ? const Color(0xff465568) : const Color(0xffd6dfe9)),
  );
}

class DesktopSendButton extends StatelessWidget {
  final TextEditingController controller;
  final VoidCallback onSend;
  const DesktopSendButton({
    super.key,
    required this.controller,
    required this.onSend,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 8),
      child: Tooltip(
        message: translate('Send'),
        child: ValueListenableBuilder(
          valueListenable: controller,
          builder: (context, value, _) => TextButton(
            onPressed: value.text.trim().isEmpty ? null : onSend,
            style: TextButton.styleFrom(
              backgroundColor: MyTheme.accent,
              foregroundColor: Colors.white,
              disabledBackgroundColor: MyTheme.accent.withAlpha(32),
              disabledForegroundColor: MyTheme.accent.withAlpha(155),
              padding: EdgeInsets.zero,
              minimumSize: const Size.square(30),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              shape: const CircleBorder(),
            ),
            child: const Icon(Icons.arrow_upward_rounded, size: 20),
          ),
        ),
      ),
    );
  }
}
