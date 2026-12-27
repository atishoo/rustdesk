import 'package:flutter/material.dart';

import '../../common.dart';
import '../../common/formatter/id_formatter.dart';
import '../../common/widgets/peer_card.dart' show PeerUiType;
import '../../consts.dart';
import '../../models/peer_model.dart';
import '../../models/peer_tab_model.dart';
import 'main_window.dart';

class CapyLinkPeerTabs extends StatelessWidget {
  final PeerTabModel model;
  final ValueChanged<int>? onSelect;

  const CapyLinkPeerTabs(
      {super.key, required this.model, required this.onSelect});

  @override
  Widget build(BuildContext context) {
    final tabs = model.visibleEnabledOrderedIndexs;
    final labels = [
      for (final tab in tabs)
        tab == PeerTabIndex.recent.index
            ? translate('Recent connections')
            : model.tabTooltip(tab),
    ];
    final style = Theme.of(context).textTheme.titleSmall!.copyWith(
          fontSize: 16,
          fontWeight: FontWeight.w600,
        );
    final labelWidth = labels.fold<double>(0, (width, label) {
      return width +
          TextPainter.computeWidth(
            text: TextSpan(text: label, style: style),
            textDirection: Directionality.of(context),
            textScaler: MediaQuery.textScalerOf(context),
          ).ceil();
    });

    return LayoutBuilder(builder: (context, constraints) {
      final available = constraints.maxWidth;
      final space = tabs.isEmpty ? 0.0 : (available - labelWidth) / tabs.length;
      final showLabels = space >= 14;
      final width =
          tabs.isEmpty ? 0.0 : (available / tabs.length).clamp(32.0, 60.0);
      return ReorderableListView(
        buildDefaultDragHandles: false,
        onReorder: model.reorder,
        scrollDirection: Axis.horizontal,
        children: [
          for (final (index, tab) in tabs.indexed)
            ReorderableDragStartListener(
              key: ValueKey(tab),
              index: index,
              child: Tooltip(
                message: showLabels ? '' : labels[index],
                child: InkWell(
                  mouseCursor: WidgetStateMouseCursor.clickable,
                  hoverColor: MyTheme.accent.withAlpha(15),
                  onTap: onSelect == null ? null : () => onSelect!(tab),
                  child: Container(
                    alignment: Alignment.center,
                    width: showLabels ? null : width,
                    padding: EdgeInsets.symmetric(
                      horizontal: showLabels ? space.clamp(14.0, 54.0) / 2 : 0,
                    ),
                    decoration: BoxDecoration(
                      border: Border(
                        bottom: BorderSide(
                          color: tab == model.currentTab
                              ? MyTheme.accent
                              : Colors.transparent,
                          width: 3,
                        ),
                      ),
                    ),
                    child: showLabels
                        ? Text(
                            labels[index],
                            style: tab == model.currentTab
                                ? style.copyWith(color: MyTheme.accent)
                                : style.copyWith(fontWeight: FontWeight.w500),
                          )
                        : Icon(model.tabIcon(tab),
                            color: tab == model.currentTab
                                ? MyTheme.accent
                                : style.color,
                            size: 20),
                  ),
                ),
              ),
            ),
        ],
      );
    });
  }
}

class CapyLinkPeerGrid extends StatelessWidget {
  final bool large;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;

  const CapyLinkPeerGrid({
    super.key,
    required this.large,
    required this.itemCount,
    required this.itemBuilder,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, size) {
      const gap = 12.0;
      final minWidth = large ? 184.0 : 220.0;
      final textHeight = MediaQuery.textScalerOf(context).scale(54);
      final columns =
          ((size.maxWidth - capyScrollGutter + gap) / (minWidth + gap)).floor();
      return GridView.builder(
        padding: EdgeInsets.zero,
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns < 1 ? 1 : columns,
          mainAxisExtent: (large ? 74 : 22) + textHeight,
          mainAxisSpacing: gap,
          crossAxisSpacing: gap,
        ),
        itemCount: itemCount,
        itemBuilder: itemBuilder,
      );
    });
  }
}

class CapyLinkPeerRow extends StatelessWidget {
  final Peer peer;
  final String alias;
  final PeerUiType view;
  final bool selected;
  final bool showNote;
  final bool hideUsername;
  final Widget trailing;
  final GestureTapUpCallback? onSecondaryTapUp;

  const CapyLinkPeerRow({
    super.key,
    required this.peer,
    required this.alias,
    required this.view,
    required this.selected,
    required this.showNote,
    required this.hideUsername,
    required this.trailing,
    required this.onSecondaryTapUp,
  });

  static Widget platformIcon(Peer peer, double size) {
    final background = switch (peer.platform) {
      kPeerPlatformWindows => const Color(0xffd5ecff),
      kPeerPlatformAndroid => const Color(0xffd4fbdb),
      kPeerPlatformLinux => const Color(0xffffe7cb),
      _ => const Color(0xffe7e8ed),
    };
    final color = peer.platform == kPeerPlatformWindows
        ? MyTheme.accent
        : const Color(0xff171920);
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * 0.23),
        color: background,
      ),
      child: peer.platform.isEmpty
          ? Icon(Icons.desktop_windows_outlined,
              size: size * 0.55, color: color)
          : ColorFiltered(
              colorFilter: ColorFilter.mode(color, BlendMode.srcIn),
              child: getPlatformImage(peer.platform, size: size * 0.6),
            ),
    );
  }

  static Widget onlineStatus(Peer peer,
      {required bool dark, required bool compact, required TextStyle style}) {
    final status = translate(peer.online ? 'Online' : 'Offline');
    final statusColor = peer.online
        ? (dark ? Colors.greenAccent : const Color(0xff078637))
        : style.color;
    return Tooltip(
      message: compact ? status : '',
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        CircleAvatar(
          radius: 4.5,
          backgroundColor: peer.online ? const Color(0xff0cba40) : style.color,
        ),
        if (!compact) ...[
          const SizedBox(width: 8),
          Flexible(
              child: Text(status,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: style.copyWith(color: statusColor))),
        ],
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final id = formatID(peer.id);
    final name = alias.isEmpty ? peer.hostname : alias;
    final secondary = dark ? Colors.white60 : const Color(0xff636b7c);
    final host = [
      if (!hideUsername && peer.username.isNotEmpty) peer.username,
      if (peer.hostname.isNotEmpty) peer.hostname,
    ].join('@');
    final details = [alias, host, id, if (showNote) peer.note]
        .where((s) => s.isNotEmpty)
        .join('\n');
    final hover = MyTheme.accent.withAlpha(dark ? 41 : 13);
    if (view != PeerUiType.list) {
      final large = view == PeerUiType.grid;
      final detail = TextStyle(fontSize: 13, height: 1.3, color: secondary);
      final extra = showNote
          ? peer.note
          : host == name
              ? ''
              : host;
      final info = Tooltip(
        message: details,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(name.isEmpty ? id : name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: large ? 16 : 15,
                    height: 1.3,
                    fontWeight: FontWeight.w600)),
            if (name.isNotEmpty) ...[
              const SizedBox(height: 3),
              Text(id,
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: detail),
            ],
            if (extra.isNotEmpty)
              Text(extra,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: detail.copyWith(fontSize: 12)),
          ],
        ),
      );
      final icon = platformIcon(peer, large ? 40 : 36);
      final border = RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(
            color: selected
                ? MyTheme.accent
                : dark
                    ? const Color(0xff41434b)
                    : const Color(0xffe1e5ed)),
      );
      return Material(
        color: selected
            ? Color.alphaBlend(hover, theme.scaffoldBackgroundColor)
            : dark
                ? theme.cardColor
                : Colors.white,
        shape: border,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onSecondaryTapUp: onSecondaryTapUp,
          hoverColor: hover,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
                large ? 14 : 10, large ? 12 : 8, 6, large ? 12 : 8),
            child: large
                ? Column(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(children: [
                        icon,
                        const SizedBox(width: 8),
                        Expanded(
                            child: Align(
                                alignment: Alignment.centerRight,
                                child: onlineStatus(peer,
                                    dark: dark,
                                    compact: false,
                                    style: detail))),
                        const SizedBox(width: 8),
                      ]),
                      Row(children: [Expanded(child: info), trailing]),
                    ],
                  )
                : LayoutBuilder(
                    builder: (context, size) => Row(children: [
                          if (size.maxWidth >= 170) ...[
                            icon,
                            const SizedBox(width: 10)
                          ],
                          Expanded(child: info),
                          const SizedBox(width: 6),
                          ConstrainedBox(
                            constraints:
                                BoxConstraints(maxWidth: size.maxWidth * .24),
                            child: onlineStatus(peer,
                                dark: dark,
                                compact: size.maxWidth < 244,
                                style: detail),
                          ),
                          const SizedBox(width: 6),
                          trailing,
                        ])),
          ),
        ),
      );
    }
    return LayoutBuilder(builder: (context, constraints) {
      final width = constraints.maxWidth;
      final wide = width >= 560;
      final compact = width < 360;
      final detailStyle = TextStyle(fontSize: wide ? 16 : 14, color: secondary);
      return InkWell(
        onSecondaryTapUp: onSecondaryTapUp,
        hoverColor: hover,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          constraints: BoxConstraints(minHeight: wide ? 76 : 72),
          decoration: BoxDecoration(
            color: selected ? hover : null,
            border: Border(bottom: BorderSide(color: theme.dividerColor)),
          ),
          child: Row(children: [
            if (width >= 190) ...[
              platformIcon(
                  peer,
                  wide
                      ? 50
                      : compact
                          ? 36
                          : 46),
              SizedBox(width: compact ? 8 : 20),
            ],
            Expanded(
              child: Tooltip(
                message: details,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(name.isEmpty ? id : name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall!.copyWith(
                            fontSize: wide ? 18 : 16,
                            fontWeight: FontWeight.w600)),
                    if (name.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(id,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: detailStyle),
                    ],
                  ],
                ),
              ),
            ),
            if (showNote)
              Flexible(
                child: Tooltip(
                  message: peer.note,
                  child: Text(peer.note,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: detailStyle),
                ),
              ),
            SizedBox(
              width: compact ? 20 : width * .28,
              child: onlineStatus(peer,
                  dark: dark, compact: compact, style: detailStyle),
            ),
            SizedBox(width: 36, child: trailing),
          ]),
        ),
      );
    });
  }
}
