import 'package:flutter/material.dart';

import '../../common.dart' show MyTheme, translate;
import '../../consts.dart' show kAllDisplayValue, kDesktopRemoteTabBarHeight;
import 'main_window.dart';
import 'menu.dart';

/// Shared styling for the four docking positions and their floating menus.
class CapyLinkToolbar extends CapyLinkMenu {
  CapyLinkToolbar(super.context);

  static const buttonSize = 32.0;
  static const popupPadding = 5.0;
  // Meet the toolbar edge (2px button margin + 4px padding). A gap lets
  // the remote canvas reclaim focus while the pointer moves into the menu.
  static const popupOffset = 6.0;
  static const buttonMargin = EdgeInsets.all(2);
  static const buttonShape =
      RoundedRectangleBorder(borderRadius: capyButtonCorners);
  Color get foreground =>
      dark ? const Color(0xffe6e8ee) : const Color(0xff344054);
  Color get muted => dark ? Colors.white60 : const Color(0xff677283);

  MenuStyle get popup => MenuStyle(
        backgroundColor: WidgetStatePropertyAll(surface.color),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        shape: WidgetStatePropertyAll(shape),
        elevation: WidgetStatePropertyAll(surface.elevation),
        padding: const WidgetStatePropertyAll(EdgeInsets.all(popupPadding)),
        // Reserve space for the tab strip and the dock when a menu grows.
        maximumSize: WidgetStatePropertyAll(Size.fromHeight(
          (MediaQuery.sizeOf(context).height -
                  kDesktopRemoteTabBarHeight -
                  buttonSize -
                  popupOffset -
                  12)
              .clamp(0.0, double.infinity),
        )),
        visualDensity: VisualDensity.standard,
      );

  ThemeData get toolbarTheme {
    final text = theme.textTheme.bodyMedium
        ?.copyWith(fontSize: 14, fontWeight: FontWeight.w400);
    return inputTheme.copyWith(
      scrollbarTheme: compactScrollbar,
      sliderTheme: theme.sliderTheme.copyWith(valueIndicatorTextStyle: text),
      menuBarTheme: const MenuBarThemeData(
          style: MenuStyle(
        padding: WidgetStatePropertyAll(EdgeInsets.zero),
        backgroundColor: WidgetStatePropertyAll(Colors.transparent),
        surfaceTintColor: WidgetStatePropertyAll(Colors.transparent),
        elevation: WidgetStatePropertyAll(0),
      )),
      menuButtonTheme: MenuButtonThemeData(
        style: MenuItemButton.styleFrom(
          textStyle: text?.copyWith(height: capyButtonLineHeight),
          shape: buttonShape,
          minimumSize: const Size(112, 34),
          padding: const EdgeInsets.symmetric(horizontal: 10),
          foregroundColor: foreground,
          disabledForegroundColor: theme.disabledColor,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          visualDensity: VisualDensity.standard,
        ).copyWith(
          mouseCursor: WidgetStateMouseCursor.clickable,
          splashFactory: NoSplash.splashFactory,
          overlayColor: WidgetStateProperty.resolveWith((states) =>
              states.contains(WidgetState.pressed)
                  ? highlight
                  : states.contains(WidgetState.hovered) ||
                          states.contains(WidgetState.focused)
                      ? (dark ? Colors.white10 : const Color(0xfff2f4f7))
                      : Colors.transparent),
        ),
      ),
      dividerTheme: DividerThemeData(
          color: border, thickness: 1, space: 11, indent: 6, endIndent: 6),
      iconTheme: theme.iconTheme.copyWith(color: muted, size: 18),
    );
  }

  ButtonStyle iconStyle({bool selected = false, bool danger = false}) {
    bool active(Set<WidgetState> states) =>
        selected ||
        states.contains(WidgetState.hovered) ||
        states.contains(WidgetState.focused) ||
        states.contains(WidgetState.pressed);
    final color = WidgetStateProperty.resolveWith<Color>((states) => danger
        ? this.danger
        : active(states)
            ? accent
            : foreground);
    return MyTheme.desktopButtonStyle.copyWith(
      padding: const WidgetStatePropertyAll(EdgeInsets.zero),
      minimumSize: const WidgetStatePropertyAll(Size.zero),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.standard,
      shape: const WidgetStatePropertyAll(buttonShape),
      foregroundColor: color,
      iconColor: color,
      overlayColor: const WidgetStatePropertyAll(Colors.transparent),
      backgroundColor: WidgetStateProperty.resolveWith((states) {
        if (danger) return this.danger.withAlpha(active(states) ? 42 : 20);
        return active(states) ? highlight : Colors.transparent;
      }),
    );
  }

  Widget monitorSegments({
    required Axis axis,
    required int current,
    required bool includeAll,
    required String Function(int) label,
    required ValueChanged<int> onSelected,
    VoidCallback? onCombine,
  }) {
    final horizontal = axis == Axis.horizontal;
    final choices = [0, 1, if (includeAll) kAllDisplayValue];
    // When "All monitors" is in the menu, span both numbered segments.
    final combined = !includeAll && current == kAllDisplayValue;
    final start = combined ? 0.0 : choices.indexOf(current) * buttonSize;
    final extent = combined ? buttonSize * 2 : buttonSize;
    const thickness = buttonSize - 6;

    Widget segment(int index) {
      final all = index == kAllDisplayValue;
      final selected = combined || current == index;
      final button = Semantics(
        selected: selected,
        inMutuallyExclusiveGroup: !combined,
        child: Tooltip(
          message: translate(label(index)),
          // Keep the other number clear when the toolbar is vertical.
          preferBelow: horizontal || onCombine == null ? null : index != 0,
          child: SizedBox(
            width: horizontal ? buttonSize : thickness,
            height: horizontal ? thickness : buttonSize,
            child: TextButton(
              style: iconStyle(selected: selected).copyWith(
                backgroundColor: selected
                    ? const WidgetStatePropertyAll(Colors.transparent)
                    : null,
              ),
              onPressed: () => onSelected(index),
              child: all
                  ? const RotatedBox(
                      quarterTurns: 1,
                      child: Icon(Icons.splitscreen_outlined, size: 17))
                  : Text('${index + 1}',
                      style: const TextStyle(
                          fontSize: 14, fontWeight: FontWeight.w600)),
            ),
          ),
        ),
      );
      if (all || onCombine == null) return button;
      return Draggable<int>(
        data: index,
        affinity: axis,
        feedback: const SizedBox.shrink(),
        child: DragTarget<int>(
          onWillAcceptWithDetails: (drag) =>
              current != kAllDisplayValue && drag.data != index,
          onAcceptWithDetails: (_) => onCombine(),
          builder: (_, __, ___) => button,
        ),
      );
    }

    return Container(
      margin: buttonMargin,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: dark ? const Color(0xff18191e) : const Color(0xfff0f2f5),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Stack(children: [
        if (combined || choices.contains(current))
          AnimatedPositionedDirectional(
            duration: const Duration(milliseconds: 160),
            curve: Curves.easeOutCubic,
            start: horizontal ? start : 0,
            top: horizontal ? 0 : start,
            width: horizontal ? extent : thickness,
            height: horizontal ? thickness : extent,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: dark ? const Color(0xff3c3f49) : Colors.white,
                borderRadius: capyButtonCorners,
                boxShadow: const [
                  BoxShadow(
                      color: Colors.black12,
                      blurRadius: 3,
                      offset: Offset(0, 1))
                ],
              ),
            ),
          ),
        Flex(
            direction: axis,
            mainAxisSize: MainAxisSize.min,
            children: choices.map(segment).toList()),
      ]),
    );
  }

  Widget separator(bool horizontal) => Padding(
        padding: horizontal
            ? const EdgeInsets.symmetric(horizontal: 6)
            : const EdgeInsets.symmetric(vertical: 6),
        child: Container(
          height: horizontal ? 18 : 1,
          width: horizontal ? 1 : 18,
          color: border,
        ),
      );
}
