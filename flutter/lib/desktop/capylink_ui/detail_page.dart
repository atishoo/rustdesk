import 'package:flutter/material.dart';

import '../../common.dart';
import '../../models/platform_model.dart';
import 'main_window.dart';

class CapyLinkSwitch extends StatelessWidget {
  final bool value;
  final ValueChanged<bool>? onChanged;

  const CapyLinkSwitch(
      {super.key, required this.value, required this.onChanged});

  // Only the switch uses the inset Material 3 thumb. Keep the app theme intact.
  static final _light = ThemeData.light(useMaterial3: true);
  static final _dark = ThemeData.dark(useMaterial3: true);

  @override
  Widget build(BuildContext context) {
    if (!isDesktop) return Switch(value: value, onChanged: onChanged);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Theme(
      data: dark ? _dark : _light,
      child: Transform.scale(
        scale: .66,
        transformHitTests: false,
        child: Switch(
          value: value,
          onChanged: onChanged,
          overlayColor: WidgetStateProperty.resolveWith((states) =>
              states.contains(WidgetState.pressed) ? Colors.transparent : null),
          focusColor: MyTheme.accent.withAlpha(46),
          hoverColor: Colors.transparent,
          thumbColor: const WidgetStatePropertyAll(Colors.white),
          trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
          trackColor: WidgetStateProperty.resolveWith((states) {
            final selected = states.contains(WidgetState.selected);
            final color = selected
                ? MyTheme.accent
                : dark
                    ? const Color(0xff606976)
                    : const Color(0xffb8bfca);
            if (states.contains(WidgetState.disabled)) {
              return color.withAlpha(105);
            }
            if (states.contains(WidgetState.hovered)) {
              return Color.lerp(
                  color, selected || dark ? Colors.white : Colors.black, .14);
            }
            return color;
          }),
        ),
      ),
    );
  }
}

class CapyLinkDetailPage extends StatelessWidget {
  final String title;
  final List<Widget> navigation;
  final Widget child;

  const CapyLinkDetailPage({
    super.key,
    required this.title,
    required this.navigation,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return LayoutBuilder(builder: (context, size) {
      final width = detailPaneWidth(size.maxWidth);
      final gutter = (size.maxWidth * .03).clamp(capyScrollGutter, 40.0);
      final panels =
          Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SizedBox(
          width: width,
          child: Material(
            color: localPaneColor(context),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 16, 14, 22),
                  child: Text(title,
                      style: TextStyle(
                        fontSize: width < 230 ? 23 : 27,
                        fontWeight: FontWeight.w700,
                        color: dark ? Colors.white : const Color(0xff0a213e),
                      )),
                ),
                Expanded(
                  child: CustomScrollView(
                    primary: false,
                    slivers: [
                      SliverPadding(
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        sliver: SliverList(
                          delegate: SliverChildListDelegate(navigation),
                        ),
                      ),
                      if (!bind.isCustomClient())
                        SliverFillRemaining(
                          hasScrollBody: false,
                          child: Align(
                            alignment: Alignment.bottomCenter,
                            child: CapyLinkArtwork(width: width),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        Expanded(
          child: Padding(
            padding: EdgeInsetsDirectional.only(
                start: gutter, end: gutter - capyScrollGutter),
            child: ScrollConfiguration(
              behavior: const CapyLinkScrollBehavior(),
              child: child,
            ),
          ),
        ),
      ]);
      // The receiver-only window can still be 280 px wide until the OS resizes it.
      if (size.maxWidth >= 600) return panels;
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: SizedBox(width: 600, child: panels),
      );
    });
  }
}

class CapyLinkNavItem extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final bool selected;
  final VoidCallback onTap;

  const CapyLinkNavItem({
    super.key,
    required this.icon,
    required this.title,
    required this.selected,
    required this.onTap,
    this.subtitle,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final color = selected
        ? (dark ? const Color(0xff83c4ff) : const Color(0xff0067e9))
        : (dark ? Colors.white : const Color(0xff17334c));
    return Semantics(
      selected: selected,
      button: true,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 5),
        child: Material(
          color: selected
              ? (dark ? const Color(0xff263f5c) : Colors.white)
              : Colors.transparent,
          borderRadius: capyButtonCorners,
          child: InkWell(
            borderRadius: capyButtonCorners,
            mouseCursor: SystemMouseCursors.click,
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(children: [
                Icon(icon, color: color, size: 21),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Tooltip(
                        message: title,
                        child: Text(title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                color: color,
                                fontSize: 16,
                                height: subtitle == null
                                    ? capyButtonLineHeight
                                    : null,
                                fontWeight: selected
                                    ? FontWeight.w600
                                    : FontWeight.w500)),
                      ),
                      if (subtitle != null) ...[
                        const SizedBox(height: 4),
                        Text(subtitle!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 14,
                                color: dark
                                    ? Colors.white70
                                    : const Color(0xff4a637c))),
                      ],
                    ],
                  ),
                ),
                if (trailing != null)
                  trailing!
                else if (selected)
                  Icon(Icons.chevron_right, size: 18, color: color),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

class CapyLinkPageTitle extends StatelessWidget {
  final String title;
  final VoidCallback? onBack;
  final Widget? subtitle;
  final Widget? action;

  const CapyLinkPageTitle(this.title,
      {super.key, this.onBack, this.subtitle, this.action});

  @override
  Widget build(BuildContext context) {
    final heading = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Tooltip(
          message: title,
          child: Text(title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style:
                  const TextStyle(fontSize: 27, fontWeight: FontWeight.w700)),
        ),
        if (subtitle != null) ...[const SizedBox(height: 9), subtitle!],
      ],
    );
    return LayoutBuilder(builder: (context, size) {
      final narrow = size.maxWidth < 480;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 16),
          Row(children: [
            if (onBack != null)
              capyIconButton(
                tooltip: translate('Back'),
                icon: Icons.arrow_back_rounded,
                onPressed: onBack,
              ),
            Expanded(child: heading),
            if (!narrow && action != null) action!,
          ]),
          if (narrow && action != null) ...[
            const SizedBox(height: 10),
            action!
          ],
          const SizedBox(height: 20),
          const Divider(height: 1),
        ],
      );
    });
  }
}
