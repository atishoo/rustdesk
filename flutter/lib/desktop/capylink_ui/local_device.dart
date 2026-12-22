import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:url_launcher/url_launcher_string.dart';

import '../../common.dart';
import '../../common/widgets/animated_rotation_widget.dart';
import '../../consts.dart';
import '../../models/platform_model.dart';
import '../../models/server_model.dart';
import '../../models/state_model.dart';
import '../pages/desktop_setting_page.dart';
import '../pages/server_page.dart' show ConnectionManager;
import '../widgets/update_progress.dart';
import 'main_window.dart';

Color _localLinkColor(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
        ? const Color(0xff90c3ff)
        : const Color(0xff0052b8);

class LocalDevicePane extends StatefulWidget {
  final Widget help;
  final GlobalKey contentKey;

  const LocalDevicePane({
    super.key,
    required this.help,
    required this.contentKey,
  });

  @override
  State<LocalDevicePane> createState() => _LocalDevicePaneState();
}

class _LocalDevicePaneState extends State<LocalDevicePane> {
  final stopped = Get.find<RxBool>(tag: 'stop-service');
  final _publicServer = RxnBool();
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    if (!bind.isOutgoingOnly()) {
      _timer = periodic_immediate(const Duration(seconds: 1), _updateStatus);
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _updateStatus() async {
    final status = jsonDecode(await bind.mainGetConnectStatus());
    if (!mounted) return;
    stateGlobal.svcStatus.value = switch (status['status_num']) {
      1 => SvcStatus.ready,
      0 => SvcStatus.connecting,
      _ => SvcStatus.notReady,
    };
    stateGlobal.incomingConnCount.value = status['incoming_conn_count'] ?? 0;
    stateGlobal.videoConnCount.value = status['video_conn_count'] ?? 0;
    _publicServer.value = await bind.mainIsUsingPublicServer();
  }

  Widget _serviceStatus() => Obx(() {
        final status = stateGlobal.svcStatus.value;
        final ready = !stopped.value && status == SvcStatus.ready;
        final public = ready && _publicServer.value == true;
        final message = stopped.value
            ? 'Service is not running'
            : status == SvcStatus.notReady
                ? 'not_ready_status'
                : !ready || _publicServer.value == null
                    ? 'connecting_status'
                    : public
                        ? 'public_server_status'
                        : 'Ready';
        return Wrap(
          spacing: 10,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(translate('Allow others to connect'),
                style:
                    const TextStyle(fontSize: 24, fontWeight: FontWeight.w700)),
            Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.circle,
                  size: 10,
                  color: ready
                      ? const Color(0xff0cbc48)
                      : status == SvcStatus.notReady
                          ? Colors.red
                          : kColorWarn),
              const SizedBox(width: 6),
              Flexible(child: Text(translate(message))),
            ]),
            if (stopped.value || (public && !bind.isIncomingOnly()))
              TextButton(
                style: capyLinkStyle(_localLinkColor(context),
                    padding: EdgeInsets.zero),
                onPressed: () async {
                  if (stopped.value) {
                    await start_service(true);
                  } else {
                    const url = 'https://rustdesk.com/pricing';
                    if (await canLaunchUrlString(url)) {
                      await launchUrlString(url);
                    }
                  }
                },
                child: Text(translate(
                    stopped.value ? 'Start service' : 'setup_server_tip')),
              ),
          ],
        );
      });

  Widget _credentials(ServerModel model, double width) {
    final showPassword = !stopped.value &&
        model.approveMode != 'click' &&
        model.verificationMethod != kUsePermanentPassword;
    final fontSize = (width * .110).clamp(24.0, 44.0);

    void copy(String value) {
      Clipboard.setData(ClipboardData(text: value));
      showToast(translate('Copied'));
    }

    Widget value(String text, {bool password = false}) => Expanded(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onDoubleTap: password && !showPassword ? null : () => copy(text),
            child: Align(
              alignment: Alignment.centerLeft,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: SelectableText(text,
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: password ? fontSize * .84 : fontSize,
                      fontWeight: FontWeight.w700,
                      height: 1.25,
                      letterSpacing: password ? 1.2 : .3,
                    )),
              ),
            ),
          ),
        );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _serviceStatus(),
        const SizedBox(height: 19),
        Text(translate('Local ID'), style: const TextStyle(fontSize: 16)),
        const SizedBox(height: 3),
        Row(children: [
          value(model.serverId.text),
          capyIconButton(
            tooltip: translate('Copy to clipboard'),
            onPressed: () => copy(model.serverId.text),
            icon: Icons.copy_rounded,
          ),
        ]),
        const Divider(height: 32),
        Text(translate('One-time Password'),
            style: const TextStyle(fontSize: 16)),
        const SizedBox(height: 3),
        Row(children: [
          value(showPassword ? model.serverPasswd.text : '-', password: true),
          if (DesktopSettingPage.tabKeys.contains(SettingsTabKey.safety))
            capyIconButton(
              tooltip: translate('Change Password'),
              onPressed: () =>
                  DesktopSettingPage.switch2page(SettingsTabKey.safety),
              icon: Icons.edit_outlined,
            ),
          if (showPassword)
            AnimatedRotationWidget(
              onPressed: () => bind.mainUpdateTemporaryPassword(),
              child: Tooltip(
                message: translate('Refresh Password'),
                child: const SizedBox.square(
                    dimension: 32,
                    child: Icon(Icons.refresh_rounded, size: 18)),
              ),
            ),
        ]),
        const SizedBox(height: 13),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Icon(Icons.verified_user_outlined, size: 16),
          const SizedBox(width: 6),
          Expanded(
              child: Text(
                  translate(
                      'Only share your ID and password with people you trust'),
                  style: const TextStyle(fontSize: 13))),
        ]),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final incomingOnly = bind.isIncomingOnly();
    final outgoingOnly = bind.isOutgoingOnly();
    final custom = bind.isCustomClient();
    final dark = Theme.of(context).brightness == Brightness.dark;
    final ink = dark ? Colors.white : const Color(0xff0a213e);
    final background = localPaneColor(context);
    return Material(
      color: background,
      child: LayoutBuilder(builder: (context, size) {
        final width = size.maxWidth;
        final padding = width * .07;
        final content = Column(
          key: widget.contentKey,
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!outgoingOnly) buildPresetPasswordWarning(),
            if (custom) ...[loadPowered(context), loadLogo()],
            Padding(
              padding: EdgeInsets.fromLTRB(padding, 4, padding, 0),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (!custom)
                      Text(translate(appName),
                          style: TextStyle(
                            fontSize: (width * .100).clamp(26.0, 40.0),
                            fontWeight: FontWeight.w800,
                          )),
                    SizedBox(
                        height: incomingOnly || size.maxHeight < 580 ? 12 : 23),
                    if (outgoingOnly)
                      Text(translate('outgoing_only_desk_tip'))
                    else
                      ListenableBuilder(
                        listenable: gFFI.serverModel,
                        builder: (_, __) =>
                            _credentials(gFFI.serverModel, width),
                      ),
                  ]),
            ),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: padding),
              child: widget.help,
            ),
            if (incomingOnly) ...[
              const Center(child: UpdateNotice()),
              const IncomingConnections(),
            ],
          ],
        );
        return DefaultTextStyle.merge(
          style: TextStyle(color: ink),
          child: IconTheme.merge(
            data: IconThemeData(color: ink),
            child: SingleChildScrollView(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minWidth: width,
                  minHeight: incomingOnly ? 0 : size.maxHeight,
                ),
                child: Column(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      if (incomingOnly)
                        SizeChangedLayoutNotifier(child: content)
                      else
                        content,
                      if (!incomingOnly && !custom)
                        CapyLinkArtwork(width: width),
                    ]),
              ),
            ),
          ),
        );
      }),
    );
  }
}

class LocalDeviceNotice extends StatelessWidget {
  final String message;
  final String? action;
  final VoidCallback? onPressed;
  final String? link;
  final IconData icon;
  final bool warning;

  const LocalDeviceNotice(
    this.message, {
    super.key,
    this.action,
    this.onPressed,
    this.link,
    this.icon = Icons.install_desktop_outlined,
    this.warning = false,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final accent = _localLinkColor(context);
    final style = capyLinkStyle(accent);
    final text = translate(message);
    final buttons =
        Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
      if (link != null)
        TextButton(
            style: style,
            onPressed: () => launchUrlString(link!),
            child: Text(translate('Help'))),
      if (action != null)
        TextButton(
          style: style,
          onPressed: onPressed,
          child: Text(translate(action!)),
        ),
    ]);
    return Container(
      margin: const EdgeInsets.only(top: 14, bottom: 6),
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      decoration: BoxDecoration(
        color: dark ? Colors.white10 : Colors.white.withAlpha(185),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
        Row(children: [
          Icon(warning ? Icons.warning_amber_rounded : icon,
              size: 18,
              color: warning
                  ? (dark ? Colors.orangeAccent : const Color(0xffa65300))
                  : accent),
          const SizedBox(width: 8),
          Expanded(
              child: Text(text,
                  style: const TextStyle(fontSize: 13, height: 1.5))),
          if (!warning)
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 108),
              child: buttons,
            ),
        ]),
        if (warning) buttons,
      ]),
    );
  }
}

class IncomingConnections extends StatelessWidget {
  const IncomingConnections({super.key});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Obx(() {
      final count = stateGlobal.incomingConnCount.value;
      final video = stateGlobal.videoConnCount.value;
      final active = count > 0;
      final label = translate('Incoming connection');
      final color = active
          ? (dark ? Colors.orangeAccent : const Color(0xffa24008))
          : Theme.of(context).textTheme.bodyMedium?.color;
      return Align(
        alignment: Alignment.centerRight,
        child: Material(
          color: active ? Colors.orange.withAlpha(31) : Colors.transparent,
          textStyle: capyButtonTextStyle(context),
          borderRadius: capyButtonCorners,
          child: InkWell(
            borderRadius: capyButtonCorners,
            mouseCursor: SystemMouseCursors.click,
            onTap: () {
              FocusManager.instance.primaryFocus?.unfocus();
              ConnectionManager.open();
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(
                    active
                        ? Icons.screen_share_outlined
                        : Icons.devices_outlined,
                    size: 20,
                    color: color),
                const SizedBox(width: 9),
                Flexible(
                  fit: active ? FlexFit.tight : FlexFit.loose,
                  child: Text(
                    [
                      active ? '$label ($count)' : label,
                      if (active && video > 0)
                        "${translate('Screen sharing')} ($video)",
                    ].join('  ·  '),
                    style: TextStyle(color: color, fontWeight: FontWeight.w500),
                  ),
                ),
                if (active) ...[
                  const SizedBox(width: 8),
                  Text(translate('Manage'),
                      style:
                          TextStyle(color: color, fontWeight: FontWeight.w600)),
                  Icon(Icons.chevron_right, size: 18, color: color),
                ],
              ]),
            ),
          ),
        ),
      );
    });
  }
}
