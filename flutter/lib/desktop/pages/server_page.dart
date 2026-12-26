import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/widgets/audio_input.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/utils/platform_channel.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';
import 'package:window_manager/window_manager.dart';

import '../../common.dart';
import '../../common/formatter/id_formatter.dart';
import '../../common/widgets/chat_page.dart';
import '../../models/platform_model.dart';
import '../../models/server_model.dart';
import '../../models/state_model.dart';
import '../capylink_ui/chat.dart';
import '../capylink_ui/file_transfer.dart';
import '../capylink_ui/incoming.dart';
import '../capylink_ui/main_window.dart';
import '../capylink_ui/menu.dart';
import '../widgets/popup_menu.dart';

class DesktopServerPage extends StatefulWidget {
  const DesktopServerPage({super.key});

  @override
  State<DesktopServerPage> createState() => _DesktopServerPageState();
}

class _DesktopServerPageState extends State<DesktopServerPage>
    with WindowListener, WidgetsBindingObserver {
  final _blocked = false.obs;

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    windowManager.removeListener(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !allowRemoteCMModification()) {
      shouldBeBlocked(_blocked, null);
    }
  }

  @override
  void onWindowClose() async {
    final model = gFFI.serverModel;
    if (model.clients.isNotEmpty) {
      model.dismissBubble();
      return;
    }
    await gFFI.close();
    if (isMacOS) {
      RdPlatformChannel.instance.terminate();
    } else {
      await windowManager.setPreventClose(false);
      await windowManager.close();
    }
  }

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider.value(
      value: gFFI.serverModel,
      child: Consumer<ServerModel>(builder: (context, model, _) {
        final request = model.pendingRequest;
        final bubble = model.bubbleClient;
        final canModify = allowRemoteCMModification();
        Widget content;
        if (request != null) {
          const size = kConnectionManagerWindowSizeClosedChat;
          content = FittedBox(
            fit: BoxFit.scaleDown,
            child: SizedBox.fromSize(
                size: size, child: buildConnectionCard(request)),
          );
          if (!canModify) content = ExcludeFocus(child: content);
        } else {
          content = Column(children: [
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanStart: (_) => windowManager.startDragging(),
              child: DesktopChatHeader(
                title: bubble == null
                    ? getWindowName()
                    : bubble.name.isEmpty
                        ? formatID(bubble.peerId)
                        : bubble.name,
                onClose: model.dismissBubble,
              ),
            ),
            Expanded(
                child: bubble == null
                    ? Center(
                        child: Text(
                            '${translate("Incoming connection")} (${model.clients.where((c) => !c.disconnected).length})'))
                    : ChatPage(type: ChatPageType.desktopCM)),
          ]);
        }
        final body = Scaffold(
            body: canModify
                ? content
                : buildRemoteBlock(
                    child: content,
                    block: _blocked,
                    mask: request == null,
                  ));
        return isLinux
            ? buildVirtualWindowFrame(context, body)
            : workaroundWindowBorder(context, body);
      }),
    );
  }
}

class ConnectionManager extends StatefulWidget {
  static void open() {
    final tabs = Get.find<DesktopTabController>();
    tabs.add(TabInfo(
      key: kTabLabelIncomingPage,
      label: kTabLabelIncomingPage,
      selectedIcon: Icons.devices,
      unselectedIcon: Icons.devices_outlined,
      page: ChangeNotifierProvider.value(
        key: const ValueKey(kTabLabelIncomingPage),
        value: gFFI.serverModel,
        child: Obx(() =>
            tabs.state.value.selectedTabInfo.key == kTabLabelIncomingPage
                ? ConnectionManager()
                : const SizedBox.shrink()),
      ),
    ));
  }

  @override
  State<ConnectionManager> createState() => ConnectionManagerState();
}

class ConnectionManagerState extends State<ConnectionManager>
    with WidgetsBindingObserver {
  final RxBool _controlPageBlock = false.obs;
  final RxBool _sidePageBlock = false.obs;
  late final bool _previousChatMode;
  int? _selectedId;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _previousChatMode = gFFI.chatModel.isConnManager;
    gFFI.chatModel.isConnManager = true;
    gFFI.serverModel.setPanelOpen(true);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    gFFI.chatModel.isConnManager = _previousChatMode;
    gFFI.serverModel.setPanelOpen(false);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden) {
      // A minimized manager must not suppress incoming chat notifications.
      gFFI.serverModel.setPanelOpen(false);
    }
    if (state != AppLifecycleState.resumed) return;
    gFFI.serverModel.setPanelOpen(true);
    if (!allowRemoteCMModification()) {
      shouldBeBlocked(_controlPageBlock, null);
      shouldBeBlocked(_sidePageBlock, null);
    }
  }

  void _select(int? id) {
    if (id == null || gFFI.serverModel.isPanelSelection(id)) return;
    setState(() => _selectedId = id);
    gFFI.serverModel.panelAction(id, 'select');
  }

  @override
  Widget build(BuildContext context) {
    final model = Provider.of<ServerModel>(context);
    return Obx(() {
      final clients = model.clients;
      if (!model.panelConnected.value || clients.isEmpty) {
        return IncomingPage.empty(
          connecting: stateGlobal.incomingConnCount.value > 0,
          retry: () => model.setPanelOpen(true),
        );
      }
      final client = clients.firstWhereOrNull((c) => c.id == _selectedId) ??
          clients.firstWhereOrNull(
              (c) => !c.disconnected && c.unreadChatMessageCount.value > 0) ??
          clients.firstWhereOrNull((c) => !c.disconnected) ??
          clients.first;
      if (!model.isPanelSelection(client.id)) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && model.clients.any((c) => c.id == client.id)) {
            _select(client.id);
          }
        });
      }
      final canModify = allowRemoteCMModification();
      final card = buildConnectionCard(client);
      final controls = canModify
          ? card
          : buildRemoteBlock(
              child: ExcludeFocus(child: card),
              block: _controlPageBlock,
              mask: false,
            );
      final side = buildSidePage(client);
      return IncomingPage(
        clients: clients,
        selected: client,
        onSelect: _select,
        controls: controls,
        side: side == null || canModify
            ? side
            : buildRemoteBlock(child: side, block: _sidePageBlock, mask: true),
      );
    });
  }

  Widget? buildSidePage(Client client) {
    if (!client.authorized ||
        !gFFI.serverModel.isPanelSelection(client.id) ||
        gFFI.chatModel.currentKey.connId != client.id) {
      return null;
    }
    if (client.isFileTransfer) return incomingTransferLog(context);
    return ChatPage(type: ChatPageType.desktopCM);
  }
}

Widget buildConnectionCard(Client client) {
  final type = client.type_();
  final permissions = !client.disconnected &&
          (type == ClientType.remote || type == ClientType.camera)
      ? _PrivilegeBoard(client: client)
      : null;
  return _CmHeader(
    key: ValueKey(client.id),
    client: client,
    permissions: permissions,
  );
}

class _CmHeader extends StatefulWidget {
  final Client client;
  final Widget? permissions;

  const _CmHeader({Key? key, required this.client, this.permissions})
      : super(key: key);

  @override
  State<_CmHeader> createState() => _CmHeaderState();
}

class _CmHeaderState extends State<_CmHeader> {
  Client get client => widget.client;

  String get elapsed => formatDurationToTime(
      Duration(seconds: max(_time.value, client.elapsedSeconds)));

  final _time = 0.obs;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _time.value = client.elapsedSeconds;
    _timer = Timer.periodic(Duration(seconds: 1), (_) {
      if (client.authorized && !client.disconnected) {
        _time.value = _time.value + 1;
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return IncomingHeader(
      client: client,
      elapsed: Obx(() => Text(elapsed)),
      actions: _CmControlPanel(client: client),
      permissions: widget.permissions,
    );
  }
}

class _PrivilegeBoard extends StatefulWidget {
  final Client client;

  const _PrivilegeBoard({Key? key, required this.client}) : super(key: key);

  @override
  State<StatefulWidget> createState() => _PrivilegeBoardState();
}

class _PrivilegeBoardState extends State<_PrivilegeBoard> {
  Client get client => widget.client;

  Widget buildPermissionIcon(
      String name, bool enabled, IconData iconData, String tooltipText,
      {required bool canModify}) {
    void switchPermission() {
      if (desktopType == DesktopType.main) {
        gFFI.serverModel.panelAction(client.id, 'permission',
            name: name, enabled: !enabled);
        return;
      }
      checkClickTime(client.id, () {
        if (!mounted) return;
        bind.cmSwitchPermission(
            connId: client.id, name: name, enabled: !enabled);
        setState(() => client.setPermission(name, !enabled));
        gFFI.serverModel.sendPanelSnapshot();
      });
    }

    return PermissionToggle(
      label: tooltipText,
      icon: iconData,
      enabled: enabled,
      onTap: canModify ? switchPermission : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final canModifyPermission =
        bind.mainGetBuildinOption(key: kOptionEnablePermChangeInAcceptWindow) !=
            'N';
    final permissions = client.type_() == ClientType.camera
        ? [
            buildPermissionIcon(
              'audio',
              client.audio,
              Icons.volume_up_rounded,
              translate('Enable audio'),
              canModify: canModifyPermission,
            ),
            buildPermissionIcon(
              'recording',
              client.recording,
              Icons.videocam_rounded,
              translate('Enable recording session'),
              canModify: canModifyPermission,
            ),
          ]
        : [
            buildPermissionIcon(
              'keyboard',
              client.keyboard,
              Icons.keyboard,
              translate('Enable keyboard/mouse'),
              canModify: canModifyPermission,
            ),
            buildPermissionIcon(
              'clipboard',
              client.clipboard,
              Icons.assignment_rounded,
              translate('Enable clipboard'),
              canModify: canModifyPermission,
            ),
            buildPermissionIcon(
              'audio',
              client.audio,
              Icons.volume_up_rounded,
              translate('Enable audio'),
              canModify: canModifyPermission,
            ),
            buildPermissionIcon(
              'file',
              client.file,
              Icons.upload_file_rounded,
              translate('Enable file copy and paste'),
              canModify: canModifyPermission,
            ),
            buildPermissionIcon(
              'restart',
              client.restart,
              Icons.restart_alt_rounded,
              translate('Enable remote restart'),
              canModify: canModifyPermission,
            ),
            buildPermissionIcon(
              'recording',
              client.recording,
              Icons.videocam_rounded,
              translate('Enable recording session'),
              canModify: canModifyPermission,
            ),
            // only windows support block input
            if (isWindows)
              buildPermissionIcon(
                'block_input',
                client.blockInput,
                Icons.block,
                translate('Enable blocking user input'),
                canModify: canModifyPermission,
              ),
            if (bind.mainSupportedPrivacyModeImpls() != '[]')
              buildPermissionIcon(
                'privacy_mode',
                client.privacyMode,
                Icons.visibility_off,
                translate('Enable privacy mode'),
                canModify: canModifyPermission,
              )
          ];
    return IncomingPermissions(permissions,
        readOnly: !canModifyPermission, pending: !client.authorized);
  }
}

class _CmControlPanel extends StatelessWidget {
  final Client client;

  const _CmControlPanel({Key? key, required this.client}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return client.authorized
        ? client.disconnected
            ? buildDisconnected(context)
            : buildAuthorized(context)
        : buildUnAuthorized(context);
  }

  Future<void> showAudioInputs(BuildContext context) async {
    final info = await AudioInput.getDevicesInfo(true, true);
    if (!context.mounted || !client.inVoiceCall || client.disconnected) return;
    final devices = info['devices'] as List<String>;
    if (devices.isEmpty) {
      msgBox(
        gFFI.sessionId,
        'custom-nocancel-info',
        'Prompt',
        'no_audio_input_device_tip',
        '',
        gFFI.dialogManager,
      );
      return;
    }

    // Anchor to the full panel so the menu leaves both call actions clear.
    final menu = CapyLinkMenu(context, width: context.size!.width);
    await menu.show([
      for (final device in devices)
        MenuEntryButton<String>(
          childBuilder: (_) => Tooltip(
            message: device,
            child: Row(children: [
              Expanded(
                child: Text(device,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        color: device == info['current'] ? menu.accent : null)),
              ),
              if (device == info['current'])
                Icon(Icons.check_rounded, size: 17, color: menu.accent),
            ]),
          ),
          proc: () => AudioInput.setDevice(device, true, true),
          dismissOnClicked: true,
        ),
    ], keepAnchorClear: true);
  }

  buildAuthorized(BuildContext context) {
    final palette = CapyLinkMenu(context);
    final bool canElevate = bind.cmCanElevate();
    final model = Provider.of<ServerModel>(context);
    final showElevation = canElevate &&
        model.showElevation &&
        client.type_() == ClientType.remote;
    return Column(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        if (client.inVoiceCall)
          Row(children: [
            Expanded(
              child: buildButton(
                context,
                color: palette.highlight,
                onClick: () => showAudioInputs(context),
                icon: Icon(Icons.mic_none_rounded,
                    color: palette.accent, size: 16),
                text: 'Audio Input',
                textColor: palette.accent,
                dropdown: true,
              ),
            ),
            Expanded(
              child: buildButton(
                context,
                color: palette.danger.withAlpha(22),
                onClick: closeVoiceCall,
                icon: Icon(Icons.call_end_rounded,
                    color: palette.danger, size: 16),
                text: 'Stop voice call',
                textColor: palette.danger,
              ),
            ),
          ]),
        if (client.incomingVoiceCall)
          Row(children: [
            Expanded(
              child: buildButton(
                context,
                color: MyTheme.accent,
                onClick: () => handleVoiceCall(true),
                icon: const Icon(Icons.call_rounded,
                    color: Colors.white, size: 16),
                text: 'Accept',
                textColor: Colors.white,
              ),
            ),
            Expanded(
              child: buildButton(
                context,
                color: palette.danger.withAlpha(22),
                onClick: () => handleVoiceCall(false),
                icon: Icon(Icons.phone_disabled_rounded,
                    color: palette.danger, size: 16),
                text: 'Dismiss',
                textColor: palette.danger,
              ),
            ),
          ]),
        Offstage(
          offstage: !client.fromSwitch,
          child: buildButton(context,
              secondary: true,
              color: Colors.purple,
              onClick: () => handleSwitchBack(context),
              icon: Icon(Icons.reply, color: Colors.white),
              text: "Switch Sides",
              textColor: Colors.white),
        ),
        Offstage(
          offstage: !showElevation,
          child: buildButton(
            context,
            secondary: true,
            color: MyTheme.accent,
            onClick: () {
              handleElevate(context);
              if (desktopType == DesktopType.cm) windowManager.minimize();
            },
            icon: Icon(
              Icons.security_rounded,
              color: Colors.white,
              size: 14,
            ),
            text: 'Elevate',
            textColor: Colors.white,
          ),
        ),
        Row(
          children: [
            Expanded(
              child: buildButton(context,
                  color: Colors.red.shade700,
                  onClick: handleDisconnect,
                  text: 'Disconnect',
                  icon: Icon(
                    Icons.link_off_rounded,
                    color: Colors.white,
                    size: 14,
                  ),
                  textColor: Colors.white),
            ),
          ],
        )
      ],
    );
  }

  buildDisconnected(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Expanded(
            child: buildButton(context,
                color: MyTheme.accent,
                onClick: handleClose,
                text: 'Close',
                textColor: Colors.white)),
      ],
    );
  }

  buildUnAuthorized(BuildContext context) {
    final bool canElevate = bind.cmCanElevate();
    final model = Provider.of<ServerModel>(context);
    final showElevation = canElevate &&
        model.showElevation &&
        client.type_() == ClientType.remote &&
        bind.mainGetBuildinOption(
                key: kOptionHideElevateButtonInAcceptWindow) !=
            'Y';
    final showAccept = model.approveMode != 'password';
    return Column(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        Offstage(
          offstage: !showElevation || !showAccept,
          child: buildButton(context, color: Colors.green[700], onClick: () {
            handleAccept(context);
            handleElevate(context);
          },
              secondary: true,
              text: 'Accept and Elevate',
              icon: Icon(
                Icons.security_rounded,
                color: Colors.white,
                size: 14,
              ),
              textColor: Colors.white,
              tooltip: 'accept_and_elevate_btn_tooltip'),
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (showAccept)
              Expanded(
                child: Column(
                  children: [
                    buildButton(
                      context,
                      color: MyTheme.accent,
                      onClick: () => handleAccept(context),
                      text: 'Accept',
                      textColor: Colors.white,
                    ),
                  ],
                ),
              ),
            Expanded(
              child: buildButton(
                context,
                color: Colors.transparent,
                border: Border.all(color: Colors.grey),
                onClick: handleDisconnect,
                text: 'Cancel',
                textColor: null,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget buildButton(BuildContext context,
      {required Color? color,
      required GestureTapCallback onClick,
      Icon? icon,
      bool secondary = false,
      BoxBorder? border,
      required String text,
      required Color? textColor,
      String? tooltip,
      bool dropdown = false}) {
    final main = desktopType == DesktopType.main;
    if (!main && secondary) {
      final dark = Theme.of(context).brightness == Brightness.dark;
      color = dark ? Colors.white12 : const Color(0xfff0f1f3);
      textColor = dark ? Colors.white : const Color(0xff0a213e);
      if (icon != null) icon = Icon(icon.icon, size: 16, color: textColor);
    }
    final btn = Container(
      constraints: BoxConstraints(minHeight: main ? 38 : 36),
      decoration: BoxDecoration(
          color: color, borderRadius: capyButtonCorners, border: border),
      child: InkWell(
        mouseCursor: SystemMouseCursors.click,
        borderRadius: capyButtonCorners,
        onTap: main ? onClick : () => checkClickTime(client.id, onClick),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (icon != null) ...[icon, const SizedBox(width: 5)],
            Flexible(
              child: Text(translate(text),
                  style: TextStyle(
                      color: textColor,
                      fontSize: main ? 15 : 14,
                      height: capyButtonLineHeight,
                      fontWeight: FontWeight.w600),
                  textAlign: TextAlign.center),
            ),
            if (dropdown)
              Icon(Icons.expand_more_rounded, color: textColor, size: 18),
          ],
        ),
      ),
    );
    return (tooltip != null
            ? Tooltip(
                message: translate(tooltip),
                child: btn,
              )
            : btn)
        .marginAll(4);
  }

  void handleDisconnect() {
    if (desktopType == DesktopType.main) {
      gFFI.serverModel.panelAction(client.id, 'disconnect');
      return;
    }
    bind.cmCloseConnection(connId: client.id);
  }

  void handleAccept(BuildContext context) {
    final model = Provider.of<ServerModel>(context, listen: false);
    if (desktopType == DesktopType.main) {
      model.panelAction(client.id, 'accept');
      return;
    }
    model.sendLoginResponse(client, true);
  }

  void handleElevate(BuildContext context) {
    final model = Provider.of<ServerModel>(context, listen: false);
    if (desktopType == DesktopType.main) {
      model.panelAction(client.id, 'elevate');
      return;
    }
    model.setShowElevation(false);
    bind.cmElevatePortable(connId: client.id);
  }

  void handleClose() async {
    if (desktopType == DesktopType.main) {
      gFFI.serverModel.panelAction(client.id, 'remove');
      return;
    }
    await bind.cmRemoveDisconnectedConnection(connId: client.id);
    if (await bind.cmGetClientsLength() == 0) {
      windowManager.close();
    }
  }

  void handleSwitchBack(BuildContext context) {
    if (desktopType == DesktopType.main) {
      gFFI.serverModel.panelAction(client.id, 'switchBack');
      return;
    }
    bind.cmSwitchBack(connId: client.id);
  }

  void handleVoiceCall(bool accept) {
    if (desktopType == DesktopType.main) {
      gFFI.serverModel.panelAction(client.id, 'voice', enabled: accept);
      return;
    }
    bind.cmHandleIncomingVoiceCall(id: client.id, accept: accept);
  }

  void closeVoiceCall() {
    if (desktopType == DesktopType.main) {
      gFFI.serverModel.panelAction(client.id, 'closeVoice');
      return;
    }
    bind.cmCloseVoiceCall(id: client.id);
  }
}

void checkClickTime(int id, Function() callback) async {
  if (allowRemoteCMModification()) {
    callback();
    return;
  }
  var clickCallbackTime = DateTime.now().millisecondsSinceEpoch;
  await bind.cmCheckClickTime(connId: id);
  Timer(const Duration(milliseconds: 120), () async {
    var d = clickCallbackTime - await bind.cmGetClickTime();
    if (d > 120) callback();
  });
}

bool allowRemoteCMModification() {
  return option2bool(kOptionAllowRemoteCmModification,
      bind.mainGetLocalOption(key: kOptionAllowRemoteCmModification));
}
