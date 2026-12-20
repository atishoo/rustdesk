import 'dart:convert';

import 'package:flutter/material.dart';

import '../../common.dart';
import '../../models/model.dart';
import '../../models/platform_model.dart';
import '../widgets/popup_menu.dart';
import 'detail_page.dart';
import 'main_window.dart';
import 'menu.dart';
import 'peer_dialog.dart';
import 'session_tools.dart';

const tunnelTitleBarHeight = 44.0;

Widget tunnelTitleBar(BuildContext context, Widget bar) {
  final palette = CapyLinkMenu(context);
  final theme = palette.theme;
  return Theme(
    data: theme.copyWith(extensions: [
      ...theme.extensions.values,
      MyTheme.tabbar(context).copyWith(
        selectedTabBackgroundColor: palette.highlight,
        selectedTextColor: palette.accent,
        selectedTabIconColor: palette.accent,
        unSelectedTabIconColor: palette.dark ? Colors.white60 : Colors.black54,
        hoverColor: theme.hoverColor,
      ),
    ]),
    child: SizedBox(height: tunnelTitleBarHeight, child: bar),
  );
}

Widget tunnelTab(Widget tab) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Material(
        color: Colors.transparent,
        borderRadius: capyButtonCorners,
        clipBehavior: Clip.antiAlias,
        child: tab,
      ),
    );

Widget tunnelNewConnection(BuildContext context, VoidCallback onPressed) {
  final palette = CapyLinkMenu(context);
  return Padding(
    padding: const EdgeInsetsDirectional.only(start: 6),
    child: TextButton.icon(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        foregroundColor:
            palette.dark ? Colors.white70 : const Color(0xff525866),
        minimumSize: const Size(0, 28),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        shape: const RoundedRectangleBorder(borderRadius: capyButtonCorners),
        textStyle: palette.theme.textTheme.bodyMedium?.copyWith(fontSize: 13),
      ),
      icon: const Icon(Icons.add_link_rounded, size: 18),
      label: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 128),
        child: Text(translate('New Connection'),
            maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
    ),
  );
}

typedef _Mapping = ({
  String name,
  int local,
  String host,
  int target,
  bool enabled
});

class TunnelMappings extends StatefulWidget {
  final FFI ffi;
  const TunnelMappings({super.key, required this.ffi});

  @override
  State<TunnelMappings> createState() => _TunnelMappingsState();
}

class _TunnelMappingsState extends State<TunnelMappings> {
  static const _option = 'port-forward-details';
  final _status = <int, String>{};
  final _rows = <_Mapping>[];
  String? _peerId;
  bool _saving = false;
  bool? _ascending;

  @override
  void initState() {
    super.initState();
    widget.ffi.ffiModel.onPortForwardStatus = _onStatus;
  }

  @override
  void dispose() {
    widget.ffi.ffiModel.onPortForwardStatus = null;
    super.dispose();
  }

  void _onStatus(int port, String state, String detail) {
    setState(() {
      if (state == 'ready') {
        // The session resolves relay suffixes and qualified device IDs.
        _peerId = detail;
        _status.clear();
        _readMappings();
      } else if (state == 'listening') {
        _status[port] = '';
      } else if (state == 'failed') {
        _status[port] = detail;
      }
    });
  }

  void _readMappings() {
    final config = jsonDecode(bind.mainGetPeerSync(id: _peerId!));
    final stored = config['ui_flutter']?[_option] as String?;
    final details = stored == null || stored.isEmpty
        ? <String, dynamic>{}
        : jsonDecode(stored) as Map<String, dynamic>;
    final active = {
      for (final rule in config['port_forwards'] as List) rule[0] as int: rule,
    };
    _rows.clear();
    // Keep the row in place when the switch moves its target in or out of port_forwards.
    for (final local in {...details.keys.map(int.parse), ...active.keys}) {
      final rule = active[local];
      final info = details['$local'];
      if (rule == null && info?['host'] == null) continue;
      _rows.add((
        name: info?['name'] as String? ?? 'TCP $local',
        local: local,
        host: (rule?[1] ?? info['host']) as String,
        target: (rule?[2] ?? info['target']) as int,
        enabled: rule != null,
      ));
    }
    _sort();
  }

  void _sort() {
    if (_ascending == null) return;
    _rows.sort((a, b) {
      final byName = a.name.toLowerCase().compareTo(b.name.toLowerCase());
      final order = byName == 0 ? a.local.compareTo(b.local) : byName;
      return _ascending! ? order : -order;
    });
  }

  Future<void> _save(_Mapping? old, _Mapping? next) async {
    if (_saving || next == old) return;
    final session = widget.ffi.sessionId;
    final keepListener = old != null &&
        next != null &&
        old.enabled &&
        next.enabled &&
        old.local == next.local &&
        old.host == next.host &&
        old.target == next.target;
    final remove = old != null && old.enabled && !keepListener;
    final add = next != null && next.enabled && !keepListener;
    // Only paused mappings need a saved target. Active targets live in port_forwards.
    final updated = _rows.toList();
    if (old == null) {
      updated.add(next!);
    } else if (next == null) {
      updated.remove(old);
    } else {
      updated[updated.indexOf(old)] = next;
    }
    final details = {
      for (final row in updated)
        '${row.local}': {
          'name': row.name,
          if (!row.enabled) ...{'host': row.host, 'target': row.target},
        },
    };
    Future<void> saveDetails() => bind.sessionSetFlutterOption(
        sessionId: session,
        k: _option,
        v: details.isEmpty ? '' : jsonEncode(details));

    setState(() => _saving = true);
    try {
      // Persist the paused target before removing it from the native active list.
      if (next?.enabled == false) await saveDetails();
      if (remove) {
        await bind.sessionRemovePortForward(
            sessionId: session, localPort: old.local);
        _status.remove(old.local);
      }
      if (add) {
        _status.remove(next.local);
        await bind.sessionAddPortForward(
            sessionId: session,
            localPort: next.local,
            remoteHost: next.host,
            remotePort: next.target);
      }
      if (next?.enabled != false) await saveDetails();
    } finally {
      if (mounted) {
        setState(() {
          _saving = false;
          _readMappings();
        });
      }
    }
    if (mounted &&
        (next == null ? _rows.contains(old) : !_rows.contains(next))) {
      throw StateError(translate('Failed to save mapping'));
    }
  }

  Future<void> _toggle(_Mapping row, bool enabled) async {
    try {
      await _save(row, (
        name: row.name,
        local: row.local,
        host: row.host,
        target: row.target,
        enabled: enabled
      ));
    } catch (_) {
      if (mounted) showToast(translate('Failed to save mapping'));
    }
  }

  void _edit({_Mapping? row, bool copy = false}) {
    final existing = copy ? null : row;
    final form = GlobalKey<FormState>();
    var name = copy
        ? translate('Copy of %name%').replaceFirst('%name%', row!.name)
        : row?.name ?? '';
    var local = existing?.local.toString() ?? '';
    var host = row?.host ?? '';
    var target = row?.target.toString() ?? '';
    String? validatePort(String? value) {
      final port = int.tryParse(value ?? '', radix: 10);
      if (port == null || port < 1 || port > 65535) {
        return translate('Invalid port');
      }
      return null;
    }

    widget.ffi.dialogManager.show((_, close, context) {
      Widget field(String label, String initial, ValueChanged<String> update,
          {String? hint,
          bool focus = false,
          bool port = false,
          FormFieldValidator<String>? validator}) {
        return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              capyLinkFieldLabel(context, translate(label)),
              TextFormField(
                initialValue: initial,
                autofocus: focus,
                keyboardType: port ? TextInputType.number : TextInputType.text,
                decoration: InputDecoration(hintText: hint),
                onChanged: update,
                validator: validator,
                autovalidateMode: AutovalidateMode.onUserInteraction,
              ).workaroundFreezeLinuxMint(),
            ]);
      }

      return PeerDialog(
        title: translate(copy
            ? 'Create copy'
            : row == null
                ? 'Add mapping'
                : 'Edit mapping'),
        onCancel: close,
        content: Form(
            key: form,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              field('Name', name, (v) => name = v,
                  focus: !copy,
                  hint: translate('Defaults to TCP and the local port')),
              const SizedBox(height: 16),
              field('Local Port', local, (v) => local = v,
                  port: true, focus: copy, hint: '1 – 65535', validator: (v) {
                final error = validatePort(v);
                if (error != null) return error;
                final port = int.parse(v!);
                if (_rows
                    .any((item) => item != existing && item.local == port)) {
                  return translate('Local port already in use');
                }
                return null;
              }),
              const SizedBox(height: 16),
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(
                    flex: 2,
                    child: field('Target address', host, (v) => host = v,
                        hint: 'localhost', validator: (value) {
                      final host = value?.trim() ?? '';
                      return RegExp(r'\s').hasMatch(host)
                          ? translate('Invalid format')
                          : null;
                    })),
                const SizedBox(width: 16),
                Expanded(
                    child: field('Target port', target, (v) => target = v,
                        port: true,
                        hint: '1 – 65535',
                        validator: validatePort)),
              ]),
            ])),
        onSubmit: () async {
          if (!form.currentState!.validate()) return;
          final port = int.parse(local);
          await _save(existing, (
            name: name.trim().isEmpty ? 'TCP $port' : name.trim(),
            local: port,
            host: host.trim().isEmpty ? 'localhost' : host.trim(),
            target: int.parse(target),
            enabled: row?.enabled ?? true,
          ));
          close();
        },
      );
    });
  }

  void _delete(_Mapping row) {
    widget.ffi.dialogManager.show((_, close, context) => PeerDialog(
          title: translate('Delete mapping'),
          destructive: true,
          onCancel: close,
          content: Text(translate('Delete mapping "%name%"?')
              .replaceFirst('%name%', row.name)),
          onSubmit: () async {
            await _save(row, null);
            close();
          },
        ));
  }

  void _menu(BuildContext anchor, _Mapping row) {
    CapyLinkMenu(anchor, width: 158).show([
      MenuEntryButton<String>(
        childBuilder: (_) =>
            capyMenuLabel(Icons.edit_outlined, translate('Edit')),
        proc: () => _edit(row: row),
        dismissOnClicked: true,
      ),
      MenuEntryButton<String>(
        childBuilder: (_) =>
            capyMenuLabel(Icons.copy_rounded, translate('Create copy')),
        proc: () => _edit(row: row, copy: true),
        dismissOnClicked: true,
      ),
      MenuEntryDivider<String>(),
      MenuEntryButton<String>(
        childBuilder: (_) => capyMenuLabel(
            Icons.delete_outline_rounded, translate('Delete'),
            danger: true),
        proc: () => _delete(row),
        dismissOnClicked: true,
      ),
    ]);
  }

  Widget _statusLabel(_Mapping row, CapyLinkMenu palette) {
    final error = row.local <= 0 || row.target <= 0
        ? translate('Invalid port')
        : _status[row.local];
    final muted = palette.dark ? Colors.white60 : const Color(0xff677283);
    final (icon, text, color) = !row.enabled
        ? (Icons.pause_circle_outline_rounded, 'Disabled', muted)
        : error == null
            ? (Icons.schedule_rounded, 'Starting', palette.accent)
            : error.isEmpty
                ? (
                    Icons.check_circle_outline_rounded,
                    'Successful',
                    palette.dark
                        ? const Color(0xff57d9ae)
                        : const Color(0xff008858)
                  )
                : (Icons.error_outline_rounded, 'Failed', palette.danger);
    return Tooltip(
      message: !row.enabled || error == null
          ? translate(text)
          : error.isEmpty
              ? translate(
                  'The local port is listening. The target is contacted on demand.')
              : error,
      child: Row(children: [
        Icon(icon, color: color, size: 17),
        const SizedBox(width: 6),
        Flexible(child: Text(translate(text), style: TextStyle(color: color))),
      ]),
    );
  }

  Widget _tableRow(CapyLinkMenu palette, [_Mapping? row]) {
    final heading = row == null;
    final muted = palette.dark ? Colors.white70 : const Color(0xff525c6c);
    Widget cell(String value) => Tooltip(
        message: value, child: Text(value, overflow: TextOverflow.ellipsis));
    final name = heading
        ? InkWell(
            onTap: () => setState(() {
                  _ascending = !(_ascending ?? false);
                  _sort();
                }),
            child: Row(children: [
              Text(translate('Name')),
              const SizedBox(width: 6),
              Icon(
                  _ascending == null
                      ? Icons.unfold_more_rounded
                      : _ascending!
                          ? Icons.arrow_upward_rounded
                          : Icons.arrow_downward_rounded,
                  size: 16,
                  color: _ascending == null ? muted : palette.accent),
            ]))
        : cell(row.name);
    final children = [
      name,
      cell(heading ? translate('Local Port') : '${row.local}'),
      cell(heading ? translate('Target address') : row.host),
      cell(heading ? translate('Target port') : '${row.target}'),
      heading ? cell(translate('Mapping status')) : _statusLabel(row, palette),
    ];
    const widths = [4, 3, 5, 3, 4];
    return Container(
      height: heading ? 42 : 54,
      padding: const EdgeInsetsDirectional.only(start: 20, end: 10),
      decoration: BoxDecoration(
          color: heading
              ? (palette.dark ? Colors.white10 : const Color(0xfff3f5f8))
              : null,
          border: Border(bottom: BorderSide(color: palette.border))),
      child: DefaultTextStyle.merge(
        style: TextStyle(
            fontSize: heading ? 13 : 14,
            color: heading
                ? muted
                : palette.dark
                    ? Colors.white
                    : Colors.black87,
            fontWeight: heading ? FontWeight.w500 : FontWeight.w400),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        child: Row(children: [
          for (var i = 0; i < children.length; i++)
            Expanded(
                flex: widths[i],
                child: Padding(
                    padding: const EdgeInsetsDirectional.only(end: 10),
                    child: children[i])),
          SizedBox(
              width: 110,
              child: heading
                  ? Padding(
                      padding: const EdgeInsetsDirectional.only(start: 12),
                      child: Text(translate('Actions')))
                  : Row(children: [
                      Semantics(
                          label: row.name,
                          child: CapyLinkSwitch(
                              value: row.enabled,
                              onChanged: _saving
                                  ? null
                                  : (value) => _toggle(row, value))),
                      Builder(
                          builder: (anchor) => IconButton(
                                tooltip: translate('More'),
                                icon: const Icon(Icons.more_horiz_rounded,
                                    size: 21),
                                onPressed:
                                    _saving ? null : () => _menu(anchor, row),
                              )),
                    ])),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = CapyLinkMenu(context);
    final muted = palette.dark ? Colors.white60 : const Color(0xff677283);
    return Scaffold(
      body: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.only(top: 8, bottom: 16),
            child: Row(children: [
              Text(translate('Mapping list'),
                  style: const TextStyle(
                      fontSize: 18, fontWeight: FontWeight.w600)),
              const Spacer(),
              FilledButton.icon(
                style: sessionToolButton(),
                icon: const Icon(Icons.add_rounded, size: 18),
                label: Text(translate('Add')),
                onPressed: _peerId == null || _saving ? null : () => _edit(),
              ),
            ]),
          ),
          _tableRow(palette),
          Expanded(
              child: _peerId == null
                  ? const Center(child: CircularProgressIndicator())
                  : _rows.isEmpty
                      ? Center(
                          child:
                              Column(mainAxisSize: MainAxisSize.min, children: [
                          Icon(Icons.compare_arrows_rounded,
                              size: 36, color: muted),
                          const SizedBox(height: 8),
                          Text(translate('No mappings'),
                              style: TextStyle(color: muted)),
                        ]))
                      : ListView.builder(
                          itemCount: _rows.length,
                          itemBuilder: (_, i) => _tableRow(palette, _rows[i]))),
          if (_rows.any((r) => r.enabled))
            Padding(
                padding: const EdgeInsets.symmetric(vertical: 14),
                child: Row(children: [
                  Icon(Icons.info_outline_rounded, size: 15, color: muted),
                  const SizedBox(width: 6),
                  Expanded(
                      child: Text(translate('not_close_tcp_tip'),
                          style: TextStyle(fontSize: 12, color: muted))),
                ])),
        ]),
      ),
    );
  }
}
