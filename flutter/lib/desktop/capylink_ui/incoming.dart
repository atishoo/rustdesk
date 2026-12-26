import 'dart:math';

import 'package:flutter/material.dart';

import '../../common.dart';
import '../../common/formatter/id_formatter.dart';
import '../../models/server_model.dart';
import '../../utils/platform_channel.dart';
import 'detail_page.dart';
import 'main_window.dart';
import 'session_tools.dart' show sessionToolButton;

({Color color, String label, IconData icon}) _status(
    BuildContext context, Client client) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  if (client.disconnected) {
    return (
      color: dark ? Colors.white60 : const Color(0xff636b7c),
      label: translate('Disconnected'),
      icon: Icons.link_off_rounded,
    );
  }
  if (!client.authorized) {
    return (
      color: dark ? Colors.orangeAccent : const Color(0xffb45600),
      label: translate('Request access to your device'),
      icon: Icons.schedule_rounded,
    );
  }
  return (
    color: dark ? Colors.greenAccent : const Color(0xff078637),
    label: translate('Connected'),
    icon: Icons.circle,
  );
}

IconData _clientIcon(Client client) => switch (client.type_()) {
      ClientType.file => Icons.folder_outlined,
      ClientType.terminal => Icons.terminal_rounded,
      ClientType.portForward => Icons.lan_outlined,
      ClientType.camera => Icons.videocam_outlined,
      ClientType.remote => Icons.desktop_windows_outlined,
    };

String _clientType(Client client) => switch (client.type_()) {
      ClientType.file => translate('Transfer file'),
      ClientType.terminal => translate('Terminal'),
      ClientType.camera => translate('View camera'),
      ClientType.portForward =>
        "${translate('TCP tunneling')} · ${client.portForward}",
      ClientType.remote => translate(client.authorized && !client.disconnected
          ? 'Screen sharing'
          : 'Control Remote Desktop'),
    };

class IncomingPage extends StatelessWidget {
  final List<Client> clients;
  final Client selected;
  final ValueChanged<int> onSelect;
  final Widget controls;
  final Widget? side;

  const IncomingPage({
    super.key,
    required this.clients,
    required this.selected,
    required this.onSelect,
    required this.controls,
    this.side,
  });

  static Widget empty({
    required bool connecting,
    required VoidCallback retry,
  }) {
    return CapyLinkDetailPage(
      title: translate('Incoming connection'),
      navigation: const [],
      child: Container(
        alignment: Alignment.center,
        padding: capyScrollPadding,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.devices_outlined, color: MyTheme.accent, size: 54),
            const SizedBox(height: 20),
            Text(
              translate(
                  connecting ? 'Connecting...' : 'No incoming connections'),
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 14),
            FilledButton.icon(
              style: sessionToolButton(),
              onPressed: retry,
              icon: const Icon(Icons.refresh_rounded, size: 17),
              label: Text(translate('Retry')),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    Widget entry(Client client) {
      final status = _status(context, client);
      return CapyLinkNavItem(
        key: ValueKey(client.id),
        icon: _clientIcon(client),
        selected: client.id == selected.id,
        title: client.name.isEmpty ? formatID(client.peerId) : client.name,
        subtitle: client.name.isEmpty ? null : formatID(client.peerId),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          unreadMessageCountBuilder(client.unreadChatMessageCount),
          const SizedBox(width: 6),
          Tooltip(
            message: status.label,
            child: Icon(status.icon,
                color: status.color,
                size: status.icon == Icons.circle ? 9 : 17),
          ),
        ]),
        onTap: () => onSelect(client.id),
      );
    }

    return CapyLinkDetailPage(
      title: translate('Incoming connection'),
      navigation: clients.map(entry).toList(),
      child: CustomScrollView(
        key: ValueKey(selected.id),
        primary: false,
        slivers: [
          SliverToBoxAdapter(child: controls),
          if (side != null) ...[
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.only(top: 20, bottom: 12),
                child: Text(
                  translate(selected.isFileTransfer ? 'Transfer file' : 'Chat'),
                  style: const TextStyle(
                      fontSize: 17, fontWeight: FontWeight.w600),
                ),
              ),
            ),
            // Leave enough height for the chat composer even in short windows.
            SliverLayoutBuilder(
              builder: (_, constraints) => SliverToBoxAdapter(
                  child: SizedBox(
                height: max(
                    236.0,
                    constraints.viewportMainAxisExtent -
                        constraints.precedingScrollExtent),
                child: side,
              )),
            ),
          ],
        ],
      ),
    );
  }
}

class IncomingHeader extends StatefulWidget {
  final Client client;
  final Widget elapsed;
  final Widget actions;
  final Widget? permissions;

  const IncomingHeader({
    super.key,
    required this.client,
    required this.elapsed,
    required this.actions,
    this.permissions,
  });

  @override
  State<IncomingHeader> createState() => _IncomingHeaderState();
}

class _IncomingHeaderState extends State<IncomingHeader> {
  bool _expanded = false;

  Widget _buildPrompt(BuildContext context, Client client) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final ink = dark ? Colors.white : const Color(0xff0a213e);
    final id = formatID(client.peerId);
    final name = client.name.isEmpty ? id : client.name;
    final voice = client.incomingVoiceCall || client.inVoiceCall;
    final status = _status(context, client);
    final top = isMacOS ? 32.0 : 18.0;
    RdPlatformChannel.instance.alignWindowButtons(top);
    final header = Container(
      color: localPaneColor(context),
      padding: EdgeInsets.fromLTRB(18, top, 18, 16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          buildAvatarWidget(
            avatar: client.avatar,
            size: 44,
            borderRadius: 10,
            fallback: Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: dark ? Colors.white12 : Colors.white,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(_clientIcon(client),
                  size: 24,
                  color: dark ? const Color(0xff75b8ff) : MyTheme.accent),
            ),
          )!,
          const SizedBox(width: 12),
          Expanded(
              child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Tooltip(
                  message: name,
                  child: Text(name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          color: ink,
                          fontSize: 19,
                          fontWeight: FontWeight.w600))),
              if (client.name.isNotEmpty) ...[
                const SizedBox(height: 3),
                Text(id,
                    style: TextStyle(color: ink.withAlpha(190), fontSize: 14)),
              ],
            ],
          )),
        ]),
        const SizedBox(height: 14),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(voice ? Icons.call_rounded : status.icon, size: 17, color: ink),
          const SizedBox(width: 6),
          Expanded(
              child: Text(
                  "${voice ? translate('Voice call') : status.label} · ${_clientType(client)}",
                  style: TextStyle(color: ink, fontSize: 13, height: 1.35))),
          if (client.authorized) widget.elapsed,
        ]),
        if (client.authorized && widget.permissions != null) ...[
          const SizedBox(height: 12),
          Row(children: [
            Icon(status.icon, color: status.color, size: 9),
            const SizedBox(width: 6),
            Expanded(child: Text(status.label, style: TextStyle(color: ink))),
            _permissionButton(context),
          ]),
        ],
      ]),
    );
    return Column(children: [
      Expanded(
          child: CustomScrollView(
        primary: false,
        slivers: [
          SliverToBoxAdapter(child: header),
          if (widget.permissions == null)
            SliverFillRemaining(
              hasScrollBody: false,
              child: ColoredBox(
                  color: localPaneColor(context),
                  child: const FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.bottomCenter,
                      child: CapyLinkArtwork(width: 300))),
            )
          else if (!client.authorized || _expanded)
            SliverToBoxAdapter(
                child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: widget.permissions,
            )),
        ],
      )),
      Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: widget.actions),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final client = widget.client;
    if (desktopType == DesktopType.cm) return _buildPrompt(context, client);
    final status = _status(context, client);
    final type = _clientType(client);
    final actionWidth = client.inVoiceCall
        ? 280.0
        : !client.authorized || client.incomingVoiceCall
            ? 244.0
            : 142.0;
    final avatar =
        buildAvatarWidget(avatar: client.avatar, size: 40, borderRadius: 10);
    final header = CapyLinkPageTitle(
      client.name.isEmpty ? formatID(client.peerId) : client.name,
      subtitle: Row(children: [
        if (avatar != null) ...[avatar, const SizedBox(width: 10)],
        Expanded(
          child: Wrap(
            spacing: 14,
            runSpacing: 5,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.circle, size: 9, color: status.color),
                const SizedBox(width: 6),
                Flexible(
                    child: Text(status.label,
                        style: TextStyle(
                            color: status.color, fontWeight: FontWeight.w500))),
              ]),
              if (client.authorized && widget.permissions != null)
                _permissionButton(context),
              if (client.name.isNotEmpty) Text(formatID(client.peerId)),
              if (client.authorized)
                Row(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.schedule_rounded, size: 16),
                  const SizedBox(width: 5),
                  widget.elapsed,
                ]),
              Text(type),
            ],
          ),
        ),
      ]),
      action: Align(
        alignment: Alignment.centerRight,
        child: SizedBox(width: actionWidth, child: widget.actions),
      ),
    );
    return Column(children: [
      header,
      if (widget.permissions != null && (!client.authorized || _expanded))
        widget.permissions!,
    ]);
  }

  Widget _permissionButton(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final accent = dark ? const Color(0xff75b8ff) : MyTheme.accent;
    return Semantics(
      expanded: _expanded,
      child: TextButton(
        onPressed: () => setState(() => _expanded = !_expanded),
        style: TextButton.styleFrom(
          foregroundColor: accent,
          backgroundColor: accent.withAlpha(dark ? 32 : 18),
          shape: const RoundedRectangleBorder(borderRadius: capyButtonCorners),
          textStyle: capyButtonTextStyle(context, fontWeight: FontWeight.w500),
          visualDensity: VisualDensity.standard,
          minimumSize: const Size(0, 28),
          padding: const EdgeInsets.only(left: 10, right: 6),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Flexible(child: Text(translate('Permissions'))),
          const SizedBox(width: 4),
          AnimatedRotation(
            turns: _expanded ? .5 : 0,
            duration: const Duration(milliseconds: 150),
            child: const Icon(Icons.keyboard_arrow_down_rounded, size: 18),
          ),
        ]),
      ),
    );
  }
}

class IncomingPermissions extends StatelessWidget {
  final List<Widget> items;
  final bool readOnly;
  final bool pending;
  const IncomingPermissions(this.items,
      {super.key, required this.readOnly, required this.pending});

  @override
  Widget build(BuildContext context) {
    final compact = desktopType == DesktopType.cm;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SizedBox(height: compact ? 14 : 20),
      if (pending || readOnly) ...[
        Row(children: [
          if (pending)
            Expanded(
              child: Text(translate('Permissions'),
                  style: TextStyle(
                      fontSize: compact ? 15 : 17,
                      fontWeight: FontWeight.w600)),
            ),
          if (readOnly) ...[
            const Icon(Icons.lock_outline_rounded, size: 16),
            const SizedBox(width: 6),
            Text(translate('Read-only')),
          ],
        ]),
        SizedBox(height: compact ? 6 : 12),
      ],
      LayoutBuilder(builder: (context, size) {
        final columnWidth =
            size.maxWidth < 465 ? size.maxWidth : (size.maxWidth - 32) / 2;
        return Wrap(
          spacing: 32,
          runSpacing: compact ? (items.length > 6 ? 1 : 12) : 4,
          children: [
            for (final item in items) SizedBox(width: columnWidth, child: item),
          ],
        );
      }),
      if (!compact) ...[
        const SizedBox(height: 18),
        const Divider(height: 1),
      ],
    ]);
  }
}

class PermissionToggle extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool enabled;
  final VoidCallback? onTap;

  const PermissionToggle({
    super.key,
    required this.label,
    required this.icon,
    required this.enabled,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final compact = desktopType == DesktopType.cm;
    return MergeSemantics(
      child: InkWell(
        borderRadius: capyButtonCorners,
        mouseCursor: WidgetStateMouseCursor.clickable,
        onTap: onTap,
        child: Container(
          padding: EdgeInsetsDirectional.only(start: capyOptionPadding.left),
          constraints: BoxConstraints(minHeight: compact ? 28 : 42),
          child: Row(children: [
            Icon(icon,
                size: compact ? 18 : 20,
                color: enabled
                    ? MyTheme.accent
                    : theme.textTheme.bodySmall?.color),
            const SizedBox(width: 10),
            Expanded(
                child: Text(label,
                    style: TextStyle(
                        fontSize: compact ? 14 : 15,
                        color: onTap == null ? theme.disabledColor : null))),
            SizedBox(
              height: compact ? 28 : null,
              child: CapyLinkSwitch(
                value: enabled,
                onChanged: onTap == null ? null : (_) => onTap!(),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
