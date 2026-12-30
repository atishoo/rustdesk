import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../consts.dart';
import '../../models/platform_model.dart';
import '../../utils/platform_channel.dart';
import '../widgets/tabbar_widget.dart';

const capyButtonRadius = 4.0;
const capyMainTitleBarHeight = 40.0;
const capyButtonCorners = BorderRadius.all(Radius.circular(capyButtonRadius));
// Keep single-line labels centered even when CJK glyphs and digits mix.
const capyButtonLineHeight = 1.0;
final capyOptionPadding =
    isDesktop ? const EdgeInsets.symmetric(horizontal: 10) : EdgeInsets.zero;

// Keep the desktop scrollbar and its track in the panel's existing margin.
const capyScrollGutter = 16.0;
const capyScrollPadding = EdgeInsetsDirectional.only(end: capyScrollGutter);

class CapyLinkScrollBehavior extends MaterialScrollBehavior {
  const CapyLinkScrollBehavior();

  @override
  Widget buildScrollbar(
      BuildContext context, Widget child, ScrollableDetails details) {
    if (axisDirectionToAxis(details.direction) == Axis.vertical) {
      child = Padding(
        padding: capyScrollPadding,
        // Nested fields and chat history have their own layout.
        child: ScrollConfiguration(
            behavior: const MaterialScrollBehavior(), child: child),
      );
    }
    return super.buildScrollbar(context, child, details);
  }
}

TextStyle? capyButtonTextStyle(BuildContext context, {FontWeight? fontWeight}) {
  final text = Theme.of(context).textTheme.bodyMedium;
  return text?.copyWith(height: capyButtonLineHeight, fontWeight: fontWeight);
}

ButtonStyle capyLinkStyle(
  Color color, {
  EdgeInsetsGeometry padding = const EdgeInsets.symmetric(horizontal: 8),
  double fontSize = 14,
  Size minimumSize = const Size(0, 32),
}) {
  return ButtonStyle(
    overlayColor: const WidgetStatePropertyAll(Colors.transparent),
    foregroundColor: WidgetStateProperty.resolveWith((states) {
      if (states.contains(WidgetState.disabled)) return null;
      if (states.contains(WidgetState.hovered) ||
          states.contains(WidgetState.pressed)) {
        return Color.lerp(color, Colors.black, .2);
      }
      if (states.contains(WidgetState.focused)) {
        return Color.lerp(color, Colors.black, .1);
      }
      return color;
    }),
    textStyle: WidgetStatePropertyAll(TextStyle(
        fontSize: fontSize, height: 1.25, decoration: TextDecoration.none)),
    padding: WidgetStatePropertyAll(padding),
    minimumSize: WidgetStatePropertyAll(minimumSize),
    visualDensity: VisualDensity.standard,
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  );
}

IconButton capyIconButton({
  required String tooltip,
  required IconData icon,
  required VoidCallback? onPressed,
  Color? color,
}) =>
    IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      mouseCursor: WidgetStateMouseCursor.clickable,
      icon: Icon(icon),
      color: color,
      iconSize: 18,
      padding: EdgeInsets.zero,
      visualDensity: VisualDensity.standard,
      constraints: const BoxConstraints.tightFor(width: 32, height: 32),
      hoverColor: MyTheme.accent.withAlpha(24),
      splashRadius: 15,
    );

double localPaneWidth(BuildContext context, double width) {
  final limit = (MediaQuery.sizeOf(context).height * .5).clamp(246.0, 440.0);
  return (width * .353).clamp(228.0, limit);
}

Color localPaneColor(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
        ? const Color(0xFF182B41)
        : const Color(0xFFB4E2FD);

double detailPaneWidth(double width) => (width * .275).clamp(196.0, 320.0);

Map<ShortcutActivator, VoidCallback> capyBackShortcuts(VoidCallback back) => {
      const SingleActivator(LogicalKeyboardKey.escape): back,
      const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true): back,
      if (isMacOS)
        const SingleActivator(LogicalKeyboardKey.bracketLeft, meta: true): back,
    };

class CapyLinkArtwork extends StatelessWidget {
  final double width;

  const CapyLinkArtwork({super.key, required this.width});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final background = localPaneColor(context);
    return DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        gradient: dark
            ? LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  background,
                  background.withAlpha(94),
                  background.withAlpha(40)
                ],
                stops: const [0, .24, 1],
              )
            : null,
      ),
      child: Image.asset(
        'assets/capylink-home.webp',
        width: width,
        height: width,
        excludeFromSemantics: true,
      ),
    );
  }
}

class CapyLinkWindow extends StatelessWidget {
  final DesktopTabController controller;
  final Widget actions;
  final Widget Function(Widget) dragRegion;
  final VoidCallback openSettings;

  const CapyLinkWindow({
    super.key,
    required this.controller,
    required this.actions,
    required this.dragRegion,
    required this.openSettings,
  });

  @override
  Widget build(BuildContext context) {
    final base = Theme.of(context);
    const shape = WidgetStatePropertyAll(
      RoundedRectangleBorder(borderRadius: capyButtonCorners),
    );
    final theme = base.copyWith(
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: base.elevatedButtonTheme.style?.copyWith(shape: shape),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: base.outlinedButtonTheme.style?.copyWith(shape: shape),
      ),
      textButtonTheme: TextButtonThemeData(
        style: base.textButtonTheme.style?.copyWith(shape: shape),
      ),
    );
    final incomingOnly = bind.isIncomingOnly();
    final window = Material(
      color: theme.scaffoldBackgroundColor,
      child: Obx(() {
        final state = controller.state.value;
        final home = state.selected == 0;
        final current = state.selectedTabInfo;
        final dark = theme.brightness == Brightness.dark;
        final backStyle = capyLinkStyle(
          dark ? Colors.white : const Color(0xff0a213e),
        ).copyWith(
          textStyle: current.key == kTabLabelIncomingPage
              ? WidgetStatePropertyAll(
                  capyButtonTextStyle(context, fontWeight: FontWeight.w500))
              : null,
          backgroundColor: WidgetStateProperty.resolveWith((states) =>
              states.contains(WidgetState.hovered)
                  ? (dark ? const Color(0xff263f5c) : Colors.white)
                  : Colors.transparent),
        );
        final titleBarHeight = home && incomingOnly
            ? kDesktopTabBarHeight
            : capyMainTitleBarHeight;
        RdPlatformChannel.instance.alignWindowButtons(titleBarHeight);

        void back() {
          if (home) return;
          FocusManager.instance.primaryFocus?.unfocus();
          controller.remove(state.selected);
        }

        return Stack(fit: StackFit.expand, children: [
          Positioned.fill(
            child: LayoutBuilder(
                builder: (context, size) => Align(
                      alignment: Alignment.centerLeft,
                      child: Container(
                        width: !home
                            ? detailPaneWidth(size.maxWidth)
                            : incomingOnly
                                ? size.maxWidth
                                : localPaneWidth(context, size.maxWidth),
                        color: localPaneColor(context),
                      ),
                    )),
          ),
          CallbackShortcuts(
            bindings: home ? const {} : capyBackShortcuts(back),
            child: FocusScope(
              autofocus: true,
              child: Column(children: [
                SizedBox(
                  height: titleBarHeight,
                  child: Row(children: [
                    if (isMacOS) const SizedBox(width: 78),
                    if (!home)
                      Padding(
                        padding: EdgeInsets.only(left: isMacOS ? 2 : 12),
                        child: Tooltip(
                          message: translate('Home'),
                          child: TextButton.icon(
                            autofocus: true,
                            onPressed: back,
                            style: backStyle,
                            icon:
                                const Icon(Icons.arrow_back_rounded, size: 19),
                            label: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 62),
                              child: Text(translate('Home'),
                                  maxLines: 1, overflow: TextOverflow.ellipsis),
                            ),
                          ),
                        ),
                      ),
                    Expanded(child: dragRegion(const SizedBox.expand())),
                    // The settings page filters restricted sections itself.
                    if (home)
                      capyIconButton(
                        tooltip: translate('Settings'),
                        onPressed: () {
                          FocusManager.instance.primaryFocus?.unfocus();
                          openSettings();
                        },
                        icon: Icons.settings_outlined,
                      ),
                    actions,
                  ]),
                ),
                Expanded(
                  child: IndexedStack(
                    index: state.selected,
                    children: [
                      for (final tab in state.tabs)
                        ExcludeFocus(
                          key: ValueKey(tab.key),
                          excluding: tab != current,
                          child: TickerMode(
                            enabled: tab == current,
                            child: tab.key == kTabLabelSettingPage
                                ? Theme(
                                    data: theme.copyWith(
                                      elevatedButtonTheme:
                                          ElevatedButtonThemeData(
                                        style: theme.elevatedButtonTheme.style
                                            ?.copyWith(
                                          elevation:
                                              const WidgetStatePropertyAll(0),
                                        ),
                                      ),
                                    ),
                                    child: tab.page)
                                : tab.page,
                          ),
                        ),
                    ],
                  ),
                ),
              ]),
            ),
          ),
        ]);
      }),
    );
    return Theme(data: theme, child: window);
  }
}
