import 'package:flutter/material.dart';

import '../../common.dart';
import '../../common/formatter/id_formatter.dart';
import '../../common/widgets/peer_card.dart'
    show TagPainter, hideUsernameOnCard;
import '../../common/widgets/peer_tab_page.dart';
import '../../models/model.dart' show ConnType;
import '../../models/peer_model.dart';
import '../../models/platform_model.dart';
import '../widgets/popup_menu.dart';
import '../widgets/update_progress.dart';
import 'local_device.dart';
import 'main_window.dart';
import 'menu.dart';
import 'peer_list.dart';

typedef ConnectAction = void Function(ConnType type, {bool requestApproval});

class ConnectionControls extends StatelessWidget {
  final Widget field;
  final ConnectAction connect;

  const ConnectionControls({
    super.key,
    required this.field,
    required this.connect,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, size) {
      final compact = size.maxHeight < 530 || size.maxWidth < 460;
      final inset = (size.maxWidth * .044).clamp(capyScrollGutter, 40.0);
      final button = Material(
        color: MyTheme.accent,
        borderRadius: capyButtonCorners,
        clipBehavior: Clip.antiAlias,
        child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              InkWell(
                mouseCursor: SystemMouseCursors.click,
                hoverColor: Colors.white12,
                onTap: () => connect(ConnType.defaultConn),
                child: Container(
                  alignment: Alignment.center,
                  width: compact ? 68 : 108,
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(translate('Connect'),
                        style: const TextStyle(
                            fontSize: 18,
                            height: capyButtonLineHeight,
                            fontWeight: FontWeight.w600,
                            color: Colors.white)),
                  ),
                ),
              ),
              const VerticalDivider(
                  color: Colors.white54, width: 1, indent: 9, endIndent: 9),
              _ConnectionMenu(connect: connect),
            ]),
      );
      return Padding(
        padding: EdgeInsetsDirectional.only(
            start: inset, end: inset - capyScrollGutter),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(height: compact ? 4 : 19),
          Row(children: [
            Flexible(
              child: Text(translate('Connect to remote device'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: compact ? 20 : 27,
                      fontWeight: FontWeight.w700)),
            ),
            Tooltip(
              message: translate(isWeb ? 'web_id_input_tip' : 'id_input_tip'),
              waitDuration: const Duration(milliseconds: 300),
              child: Builder(
                builder: (context) => InkWell(
                  customBorder: const CircleBorder(),
                  onTap: () => context
                      .findAncestorStateOfType<TooltipState>()
                      ?.ensureTooltipVisible(),
                  child: Padding(
                    padding: const EdgeInsets.all(6),
                    child: Icon(Icons.help_outline,
                        size: 16, color: Theme.of(context).hintColor),
                  ),
                ),
              ),
            ),
            const SizedBox(width: capyScrollGutter),
          ]),
          SizedBox(height: compact ? 10 : 19),
          SizedBox(
            height: compact ? 42 : 48,
            child:
                Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Expanded(
                child: Theme(
                  data: Theme.of(context)
                      .copyWith(visualDensity: VisualDensity.standard),
                  child: field,
                ),
              ),
              SizedBox(width: compact ? 8 : 14),
              Padding(padding: capyScrollPadding, child: button),
            ]),
          ),
          SizedBox(height: compact ? 12 : 33),
          const Expanded(
            child: ScrollConfiguration(
                behavior: CapyLinkScrollBehavior(), child: PeerTabPage()),
          ),
          Padding(
            padding: capyScrollPadding,
            child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Flexible(child: UpdateNotice()),
                  if (!bind.isOutgoingOnly())
                    IncomingConnections(bottomInset: inset),
                ]),
          ),
        ]),
      );
    });
  }
}

class ConnectionSuggestions extends StatelessWidget {
  final double width;
  final List<Peer> peers;
  final String query;
  final bool loading;
  final ValueChanged<Peer> onSelected;

  const ConnectionSuggestions({
    super.key,
    required this.width,
    required this.peers,
    required this.query,
    required this.loading,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    if (peers.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final popup = CapyLinkMenu(context);
    final surface = popup.surface;
    final compact = width < 300;
    const rowHeight = 54.0;
    final secondary = dark ? Colors.white60 : const Color(0xff636b7c);
    final detail =
        theme.textTheme.bodySmall!.copyWith(color: secondary, fontSize: 13);
    // Numeric IDs may have grouping spaces inside the matched digits.
    final pattern = RegExp(
        int.tryParse(query) == null
            ? RegExp.escape(query)
            : query.split('').map(RegExp.escape).join(' ?'),
        caseSensitive: false);
    Text highlighted(String text, TextStyle style) {
      final spans = <TextSpan>[];
      var start = 0;
      for (final match in pattern.allMatches(text)) {
        spans.add(TextSpan(text: text.substring(start, match.start)));
        spans.add(
            TextSpan(text: match[0], style: TextStyle(color: popup.accent)));
        start = match.end;
      }
      spans.add(TextSpan(text: text.substring(start)));
      return Text.rich(TextSpan(children: spans),
          style: style, maxLines: 1, overflow: TextOverflow.ellipsis);
    }

    Widget item(BuildContext context, int index) {
      final peer = peers[index];
      final id = formatID(peer.id);
      final host = [
        if (hideUsernameOnCard != true && peer.username.isNotEmpty)
          peer.username,
        if (peer.hostname.isNotEmpty) peer.hostname,
      ].join('@');
      final title = peer.displayAlias.isNotEmpty ? peer.displayAlias : id;
      final subtitle = [
        if (peer.displayAlias.isNotEmpty) id,
        if (host.isNotEmpty) host
      ].join('  ·  ');
      final tags = peer.tags
          .take(25)
          .map((tag) => gFFI.abModel.getCurrentAbTagColor(tag))
          .toList();
      return Tooltip(
        message: [
          title,
          if (subtitle.isNotEmpty) subtitle,
          if (peer.tags.isNotEmpty)
            '${translate('Tags')}: ${peer.tags.join(', ')}',
        ].join('\n'),
        child: InkWell(
          borderRadius: capyButtonCorners,
          mouseCursor: SystemMouseCursors.click,
          hoverColor: theme.colorScheme.onSurface.withAlpha(dark ? 24 : 16),
          onTap: () => onSelected(peer),
          child: Stack(children: [
            Container(
              constraints: const BoxConstraints(minHeight: rowHeight),
              padding: EdgeInsets.symmetric(
                  horizontal: compact ? 6 : 10, vertical: 6),
              child: Row(children: [
                if (width >= 180) ...[
                  CapyLinkPeerRow.platformIcon(peer, 34),
                  const SizedBox(width: 10),
                ],
                Expanded(
                    child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    highlighted(
                        title,
                        theme.textTheme.titleSmall!.copyWith(
                            fontSize: 14, fontWeight: FontWeight.w600)),
                    if (subtitle.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      highlighted(subtitle, detail),
                    ],
                  ],
                )),
                const SizedBox(width: 8),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: width * .3),
                  child: CapyLinkPeerRow.onlineStatus(peer,
                      dark: dark, compact: compact, style: detail),
                ),
              ]),
            ),
            if (tags.isNotEmpty)
              Positioned(
                  top: 3,
                  right: 8,
                  child: CustomPaint(
                      painter: TagPainter(radius: 3, colors: tags))),
          ]),
        ),
      );
    }

    return Align(
      alignment: Alignment.topLeft,
      child: Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Material(
          color: surface.color,
          elevation: surface.elevation!,
          shape: surface.shape,
          clipBehavior: Clip.antiAlias,
          child: SizedBox(
            width: width,
            child: loading
                ? const SizedBox(
                    height: 60,
                    child: Center(
                        child: SizedBox.square(
                            dimension: 20,
                            child: CircularProgressIndicator(strokeWidth: 2))))
                : ConstrainedBox(
                    constraints:
                        const BoxConstraints(maxHeight: rowHeight * 5 + 12),
                    child: ScrollbarTheme(
                      data: popup.compactScrollbar,
                      child: ListView.builder(
                        key: ValueKey(query),
                        primary: false,
                        shrinkWrap: true,
                        padding: const EdgeInsets.all(6),
                        itemCount: peers.length,
                        itemBuilder: item,
                      ),
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}

class _ConnectionMenu extends StatefulWidget {
  final ConnectAction connect;

  const _ConnectionMenu({required this.connect});

  @override
  State<_ConnectionMenu> createState() => _ConnectionMenuState();
}

class _ConnectionMenuState extends State<_ConnectionMenu> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: translate('More'),
      child: InkWell(
        mouseCursor: SystemMouseCursors.click,
        hoverColor: Colors.white12,
        onTap: _showMenu,
        child: Semantics(
          button: true,
          expanded: _open,
          child: SizedBox(
            width: 36,
            child: AnimatedRotation(
              turns: _open ? .5 : 0,
              duration: const Duration(milliseconds: 150),
              child: const Icon(Icons.keyboard_arrow_down_rounded,
                  size: 18, color: Colors.white),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _showMenu() async {
    if (_open) return;
    final modes = [
      ConnType.fileTransfer,
      if (!isViewCameraMenuHidden()) ConnType.viewCamera,
      if (!isTerminalMenuHidden()) ConnType.terminal,
      if (isDesktop && !isTcpTunnelingMenuHidden()) ConnType.portForward,
    ];

    MenuEntryButton<String> action(ConnType type, {bool approval = false}) =>
        MenuEntryButton(
          childBuilder: (_) => connectionMenuLabel(type),
          proc: () => widget.connect(type, requestApproval: approval),
          dismissOnClicked: true,
        );

    final entries = [
      ...modes.map(action),
      MenuEntryDivider<String>(),
      MenuEntrySubMenu<String>(
        text: translate('Request approval'),
        dismissParentOnCanceled: true,
        entries: [
          action(ConnType.defaultConn, approval: true),
          for (final mode in modes) action(mode, approval: true),
        ],
      ),
    ];
    setState(() => _open = true);
    try {
      await CapyLinkMenu(context).show(entries);
    } finally {
      if (mounted) setState(() => _open = false);
    }
  }
}
