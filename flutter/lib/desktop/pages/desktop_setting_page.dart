import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/audio_input.dart';
import 'package:flutter_hbb/common/widgets/setting_widgets.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/pages/desktop_home_page.dart';
import 'package:flutter_hbb/common/widgets/keyboard_shortcuts/page_body.dart';
import 'package:flutter_hbb/desktop/pages/desktop_keyboard_shortcuts_page.dart';
import 'package:flutter_hbb/desktop/pages/desktop_tab_page.dart';
import 'package:flutter_hbb/desktop/widgets/remote_toolbar.dart';
import 'package:flutter_hbb/mobile/widgets/dialog.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/printer_model.dart';
import 'package:flutter_hbb/models/server_model.dart';
import 'package:flutter_hbb/models/shortcut_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:url_launcher/url_launcher_string.dart';

import '../../common/widgets/dialog.dart';
import '../../common/widgets/login.dart';
import '../capylink_ui/account.dart';
import '../capylink_ui/detail_page.dart';
import '../capylink_ui/main_window.dart'
    show
        capyButtonCorners,
        capyButtonLineHeight,
        capyLinkStyle,
        capyOptionPadding,
        capyScrollPadding;
import '../capylink_ui/menu.dart';
import '../capylink_ui/peer_dialog.dart';
import '../capylink_ui/settings.dart';
import '../capylink_ui/system_permissions.dart';

const double _kTabWidth = 200;
const double _kTabHeight = 42;
const double _kCardFixedWidth = 540;
final double _kContentHMargin = isDesktop ? 0 : 15;
final double _kOptionLeftMargin = isDesktop ? 0 : 10;
const double _kListViewBottomMargin = 15;
const double _kTitleFontSize = 20;
const double _kContentFontSize = 15;
const Color _accentColor = MyTheme.accent;
const String _kSettingPageControllerTag = 'settingPageController';
const String _kSettingPageTabKeyTag = 'settingPageTabKey';

class _TabInfo {
  late final SettingsTabKey key;
  late final String label;
  late final IconData unselected;
  late final IconData selected;
  _TabInfo(this.key, this.label, this.unselected, this.selected);
}

enum SettingsTabKey {
  general,
  safety,
  systemPermissions,
  network,
  display,
  account,
  printer,
  about,
}

class DesktopSettingPage extends StatefulWidget {
  final SettingsTabKey initialTabkey;
  static final List<SettingsTabKey> tabKeys = [
    if (bind.mainGetBuildinOption(key: kOptionHideGeneralSetting) != 'Y')
      SettingsTabKey.general,
    if (!isWeb &&
        !bind.isOutgoingOnly() &&
        !bind.isDisableSettings() &&
        bind.mainGetBuildinOption(key: kOptionHideSecuritySetting) != 'Y')
      SettingsTabKey.safety,
    if (isMacOS && isDesktop) SettingsTabKey.systemPermissions,
    if (!bind.isDisableSettings() &&
        bind.mainGetBuildinOption(key: kOptionHideNetworkSetting) != 'Y')
      SettingsTabKey.network,
    if (!bind.isIncomingOnly()) SettingsTabKey.display,
    if (!bind.isDisableAccount()) SettingsTabKey.account,
    if (isWindows &&
        !bind.isDisableSettings() &&
        bind.mainGetBuildinOption(key: kOptionHideRemotePrinterSetting) != 'Y')
      SettingsTabKey.printer,
    SettingsTabKey.about,
  ];

  DesktopSettingPage({Key? key, required this.initialTabkey}) : super(key: key);

  @override
  State<DesktopSettingPage> createState() =>
      _DesktopSettingPageState(initialTabkey);

  static void switch2page(SettingsTabKey page) {
    try {
      int index = tabKeys.indexOf(page);
      if (index == -1) {
        return;
      }
      if (Get.isRegistered<PageController>(tag: _kSettingPageControllerTag) &&
          Get.isRegistered<Rx<SettingsTabKey>>(tag: _kSettingPageTabKeyTag)) {
        DesktopTabPage.onAddSetting(initialPage: page);
        PageController controller =
            Get.find<PageController>(tag: _kSettingPageControllerTag);
        Rx<SettingsTabKey> selected =
            Get.find<Rx<SettingsTabKey>>(tag: _kSettingPageTabKeyTag);
        selected.value = page;
        controller.jumpToPage(index);
      } else {
        DesktopTabPage.onAddSetting(initialPage: page);
      }
    } catch (e) {
      debugPrintStack(label: '$e');
    }
  }
}

class _DesktopSettingPageState extends State<DesktopSettingPage>
    with
        TickerProviderStateMixin,
        AutomaticKeepAliveClientMixin,
        WidgetsBindingObserver {
  late PageController controller;
  late Rx<SettingsTabKey> selectedTab;

  @override
  bool get wantKeepAlive => true;

  final RxBool _block = false.obs;
  final RxBool _canBeBlocked = false.obs;
  final _showShortcuts = false.obs;
  Timer? _videoConnTimer;

  _DesktopSettingPageState(SettingsTabKey initialTabkey) {
    var initialIndex = DesktopSettingPage.tabKeys.indexOf(initialTabkey);
    if (initialIndex == -1) {
      initialIndex = 0;
    }
    selectedTab = DesktopSettingPage.tabKeys[initialIndex].obs;
    Get.put<Rx<SettingsTabKey>>(selectedTab, tag: _kSettingPageTabKeyTag);
    controller = PageController(initialPage: initialIndex);
    Get.put<PageController>(controller, tag: _kSettingPageControllerTag);
    controller.addListener(() {
      if (controller.page != null) {
        int page = controller.page!.toInt();
        if (page < DesktopSettingPage.tabKeys.length) {
          selectedTab.value = DesktopSettingPage.tabKeys[page];
          if (selectedTab.value != SettingsTabKey.general) {
            _showShortcuts.value = false;
          }
        }
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.resumed) {
      shouldBeBlocked(_block, canBeBlocked);
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _videoConnTimer =
        periodic_immediate(Duration(milliseconds: 1000), () async {
      if (!mounted) {
        return;
      }
      final blocked = await canBeBlocked();
      if (!mounted) {
        return;
      }
      _canBeBlocked.value = blocked;
    });
  }

  @override
  void dispose() {
    _videoConnTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    Get.delete<PageController>(tag: _kSettingPageControllerTag);
    Get.delete<Rx<SettingsTabKey>>(tag: _kSettingPageTabKeyTag);
    // Get.delete does not dispose a plain ChangeNotifier.
    controller.dispose();
    super.dispose();
  }

  List<_TabInfo> _settingTabs() {
    final List<_TabInfo> settingTabs = <_TabInfo>[];
    for (final tab in DesktopSettingPage.tabKeys) {
      switch (tab) {
        case SettingsTabKey.general:
          settingTabs.add(_TabInfo(
              tab, 'General', Icons.settings_outlined, Icons.settings));
          break;
        case SettingsTabKey.safety:
          settingTabs.add(_TabInfo(tab, 'Security',
              Icons.enhanced_encryption_outlined, Icons.enhanced_encryption));
          break;
        case SettingsTabKey.systemPermissions:
          settingTabs.add(_TabInfo(tab, 'System permissions',
              Icons.verified_user_outlined, Icons.verified_user));
          break;
        case SettingsTabKey.network:
          settingTabs
              .add(_TabInfo(tab, 'Network', Icons.link_outlined, Icons.link));
          break;
        case SettingsTabKey.display:
          settingTabs.add(_TabInfo(tab, 'Display',
              Icons.desktop_windows_outlined, Icons.desktop_windows));
          break;
        case SettingsTabKey.account:
          settingTabs.add(
              _TabInfo(tab, 'Account', Icons.person_outline, Icons.person));
          break;
        case SettingsTabKey.printer:
          settingTabs
              .add(_TabInfo(tab, 'Printer', Icons.print_outlined, Icons.print));
          break;
        case SettingsTabKey.about:
          settingTabs
              .add(_TabInfo(tab, 'About', Icons.info_outline, Icons.info));
          break;
      }
    }
    return settingTabs;
  }

  List<Widget> _children() {
    final children = List<Widget>.empty(growable: true);
    final inputs =
        isDesktop ? CapyLinkMenu(context).inputTheme : Theme.of(context);
    for (final tab in DesktopSettingPage.tabKeys) {
      switch (tab) {
        case SettingsTabKey.general:
          children.add(Theme(
            data: inputs,
            child: _General(
              onConfigure: isDesktop
                  ? () {
                      FocusManager.instance.primaryFocus?.unfocus();
                      _showShortcuts.value = true;
                    }
                  : null,
            ),
          ));
          break;
        case SettingsTabKey.safety:
          children.add(Theme(data: inputs, child: const _Safety()));
          break;
        case SettingsTabKey.systemPermissions:
          children.add(const SystemPermissions());
          break;
        case SettingsTabKey.network:
          children.add(const _Network());
          break;
        case SettingsTabKey.display:
          children.add(Theme(data: inputs, child: const _Display()));
          break;
        case SettingsTabKey.account:
          children.add(const _Account());
          break;
        case SettingsTabKey.printer:
          children.add(const _Printer());
          break;
        case SettingsTabKey.about:
          children.add(const _About());
          break;
      }
    }
    return children;
  }

  Widget _buildBlock(Widget child) {
    // check both mouseMoveTime and videoConnCount
    return Obx(() {
      final videoConnBlock =
          _canBeBlocked.value && stateGlobal.videoConnCount > 0;
      return Stack(children: [
        buildRemoteBlock(
          block: _block,
          mask: false,
          use: canBeBlocked,
          child: preventMouseKeyBuilder(
            child: child,
            block: videoConnBlock,
          ),
        ),
        if (videoConnBlock)
          Container(
            color: Colors.black.withOpacity(0.5),
          )
      ]);
    });
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final tabs = _settingTabs();
    final pages = PageView(
      controller: controller,
      physics: NeverScrollableScrollPhysics(),
      children: _children(),
    );
    if (isDesktop) {
      final content = Column(children: [
        Padding(
          padding: capyScrollPadding,
          child: Obx(() => CapyLinkPageTitle(translate(
              tabs.firstWhere((tab) => tab.key == selectedTab.value).label))),
        ),
        Expanded(child: pages),
      ]);
      return _buildBlock(CapyLinkDetailPage(
        title: translate('Settings'),
        navigation: [for (final tab in tabs) _listItem(tab: tab)],
        child: Obx(() => IndexedStack(
              sizing: StackFit.expand,
              index: _showShortcuts.value ? 1 : 0,
              children: [
                ExcludeFocus(excluding: _showShortcuts.value, child: content),
                if (_showShortcuts.value)
                  DesktopKeyboardShortcutsPage(
                    onBack: () => _showShortcuts.value = false,
                  ),
              ],
            )),
      ));
    }
    return Scaffold(
      backgroundColor: Theme.of(context).colorScheme.background,
      body: _buildBlock(Row(
        children: <Widget>[
          SizedBox(
            width: _kTabWidth,
            child: Column(
              children: [
                _header(context),
                Flexible(child: _listView(tabs: tabs)),
              ],
            ),
          ),
          const VerticalDivider(width: 1),
          Expanded(
            child: Container(
              color: Theme.of(context).scaffoldBackgroundColor,
              child: pages,
            ),
          )
        ],
      )),
    );
  }

  Widget _header(BuildContext context) {
    final settingsText = Text(
      translate('Settings'),
      textAlign: TextAlign.left,
      style: const TextStyle(
        color: _accentColor,
        fontSize: _kTitleFontSize,
        fontWeight: FontWeight.w400,
      ),
    );
    return Row(
      children: [
        if (isWeb)
          IconButton(
            onPressed: () {
              if (Navigator.canPop(context)) {
                Navigator.pop(context);
              }
            },
            icon: Icon(Icons.arrow_back),
          ).marginOnly(left: 5),
        if (isWeb)
          SizedBox(
            height: 62,
            child: Align(
              alignment: Alignment.center,
              child: settingsText,
            ),
          ).marginOnly(left: 20),
        if (!isWeb)
          SizedBox(
            height: 62,
            child: settingsText,
          ).marginOnly(left: 20, top: 10),
        const Spacer(),
      ],
    );
  }

  Widget _listView({required List<_TabInfo> tabs}) {
    final scrollController = ScrollController();
    return ListView(
      controller: scrollController,
      children: tabs.map((tab) => _listItem(tab: tab)).toList(),
    );
  }

  Widget _listItem({required _TabInfo tab}) {
    return Obx(() {
      final selected = tab.key == selectedTab.value;
      void select() {
        _showShortcuts.value = false;
        if (selectedTab.value != tab.key) {
          final index = DesktopSettingPage.tabKeys.indexOf(tab.key);
          if (index == -1) return;
          controller.jumpToPage(index);
        }
        selectedTab.value = tab.key;
      }

      if (isDesktop) {
        return CapyLinkNavItem(
          icon: selected ? tab.selected : tab.unselected,
          title: translate(tab.label),
          selected: selected,
          onTap: select,
        );
      }
      return SizedBox(
        width: _kTabWidth,
        height: _kTabHeight,
        child: InkWell(
          onTap: select,
          child: Row(children: [
            Container(
              width: 4,
              height: _kTabHeight * 0.7,
              color: selected ? _accentColor : null,
            ),
            Icon(
              selected ? tab.selected : tab.unselected,
              color: selected ? _accentColor : null,
              size: 20,
            ).marginOnly(left: 13, right: 10),
            Text(
              translate(tab.label),
              style: TextStyle(
                  color: selected ? _accentColor : null,
                  fontWeight: FontWeight.w400,
                  fontSize: _kContentFontSize),
            ),
          ]),
        ),
      );
    });
  }
}

//#region pages

class _General extends StatefulWidget {
  final VoidCallback? onConfigure;
  const _General({this.onConfigure});

  @override
  State<_General> createState() => _GeneralState();
}

class _GeneralState extends State<_General> {
  final RxBool serviceStop =
      isWeb ? RxBool(false) : Get.find<RxBool>(tag: 'stop-service');
  RxBool serviceBtnEnabled = true.obs;
  final GlobalKey _minToolbarOptionKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final scrollController = ScrollController();
    return ListView(
      controller: scrollController,
      children: [
        if (!isWeb) service(),
        if (isMacOS) const LocalComputerUseSetting(),
        theme(),
        if (isDesktop)
          CapyLinkSettingsSection(
              title: translate('Language'), action: language())
        else
          _Card(title: 'Language', children: [language()]),
        if (!isWeb) hwcodec(),
        if (!isWeb) audio(context),
        if (!isWeb) record(context),
        if (!isWeb) WaylandCard(),
        other(),
        if (!bind.isIncomingOnly()) keyboardShortcuts(),
      ],
    ).marginOnly(bottom: _kListViewBottomMargin);
  }

  Widget keyboardShortcuts() {
    // The bindings JSON (LocalConfig key `keyboard-shortcuts`) holds three
    // flags + the bindings list: {enabled, pass_through, bindings}. When the
    // master is off, the pass-through toggle and the Configure entry are
    // hidden — both are meaningless without an active matcher.
    return StatefulBuilder(builder: (context, setLocalState) {
      final enabled = ShortcutModel.isEnabled();
      return _Card(title: 'Keyboard shortcuts', children: [
        _OptionCheckBox(
          context,
          'Enable keyboard shortcuts in remote session',
          kShortcutLocalConfigKey,
          isServer: false,
          optGetter: ShortcutModel.isEnabled,
          optSetter: (_, v) async {
            await ShortcutModel.setEnabled(v);
            setLocalState(() {});
          },
        ),
        if (enabled) ...[
          _OptionCheckBox(
            context,
            'Pass-through to remote',
            kShortcutLocalConfigKey,
            isServer: false,
            optGetter: ShortcutModel.isPassThrough,
            optSetter: (_, v) async {
              await ShortcutModel.setPassThrough(v);
              setLocalState(() {});
            },
            trailing: const InfoTooltipIcon(tipKey: 'shortcut-passthrough-tip'),
          ),
          _ShortcutsConfigureRow(onTap: widget.onConfigure),
        ],
      ]);
    });
  }

  Widget theme() {
    final current = MyTheme.getThemeModePreference().toShortString();
    onChanged(String value) async {
      await MyTheme.changeDarkMode(MyTheme.themeModeFromString(value));
      setState(() {});
    }

    final isOptFixed = isOptionFixed(kCommConfKeyTheme);
    if (isDesktop) {
      return CapyLinkThemeSetting(
          value: current, onChanged: isOptFixed ? null : onChanged);
    }
    return _Card(title: 'Theme', children: [
      _Radio<String>(context,
          value: 'light',
          groupValue: current,
          label: 'Light',
          onChanged: isOptFixed ? null : onChanged),
      _Radio<String>(context,
          value: 'dark',
          groupValue: current,
          label: 'Dark',
          onChanged: isOptFixed ? null : onChanged),
      _Radio<String>(context,
          value: 'system',
          groupValue: current,
          label: 'Follow System',
          onChanged: isOptFixed ? null : onChanged),
    ]);
  }

  Widget service() {
    if (bind.isOutgoingOnly()) {
      return const Offstage();
    }

    final hideStopService =
        bind.mainGetBuildinOption(key: kOptionHideStopService) == 'Y';

    return Obx(() {
      if (hideStopService && !serviceStop.value) {
        return const Offstage();
      }

      return CapyLinkServiceSetting(
        stopped: serviceStop.value,
        status: stateGlobal.svcStatus.value,
        onPressed: !serviceBtnEnabled.value
            ? null
            : () async {
                serviceBtnEnabled.value = false;
                await start_service(serviceStop.value);
                Future.delayed(const Duration(seconds: 1), () {
                  serviceBtnEnabled.value = true;
                });
              },
      );
    });
  }

  Widget other() {
    final incomingOnly = bind.isIncomingOnly();
    final outgoingOnly = bind.isOutgoingOnly();
    final showAutoUpdate = (isWindows && bind.mainIsInstalled()) ||
    (isMacOS && bind.mainIsInstalled() && bind.mainIsInstalledDaemon(prompt: false) && !bind.isCustomClient());
    final children = <Widget>[
      if (!isWeb && isWindows && !incomingOnly)
        _OptionCheckBox(
          context,
          'Enable Unicode input',
          kOptionAllowUnicodeInput,
          isServer: false,
          trailing: const InfoTooltipIcon(tipKey: 'unicode-input-tip'),
        ),
      if (!isWeb && !incomingOnly)
        _OptionCheckBox(context, 'Confirm before closing multiple tabs',
            kOptionEnableConfirmClosingTabs,
            isServer: false),
      if (!incomingOnly)
        _OptionCheckBox(
          context,
          'allow-remote-toolbar-docking-any-edge',
          kOptionAllowMultiEdgeToolbarDock,
          isServer: false,
          update: (_) {
            reloadAllWindows();
          },
        ),
      if (!isWeb && !outgoingOnly)
        _OptionCheckBox(context, 'Adaptive bitrate', kOptionEnableAbr),
      if (!isWeb) wallpaper(),
      if (!isWeb && !incomingOnly) ...[
        _OptionCheckBox(
          context,
          'Open connection in new tab',
          kOptionOpenNewConnInTabs,
          isServer: false,
        ),
        Tooltip(
          message: translate('port-forward-mux-tip'),
          child: _OptionCheckBox(
            context,
            'Reuse one connection for port forwarding',
            kOptionEnablePortForwardMux,
            isServer: false,
          ),
        ),
        // though this is related to GUI, but opengl problem affects all users, so put in config rather than local
        if (isLinux)
          Tooltip(
            message: translate('software_render_tip'),
            child: _OptionCheckBox(
              context,
              "Always use software rendering",
              kOptionAllowAlwaysSoftwareRender,
            ),
          ),
        if (!isWeb)
          Tooltip(
            message: translate('texture_render_tip'),
            child: _OptionCheckBox(
              context,
              "Use texture rendering",
              kOptionTextureRender,
              optGetter: bind.mainGetUseTextureRender,
              optSetter: (k, v) async =>
                  await bind.mainSetLocalOption(key: k, value: v ? 'Y' : 'N'),
            ),
          ),
        if (isWindows)
          Tooltip(
            message: translate('d3d_render_tip'),
            child: _OptionCheckBox(
              context,
              "Use D3D rendering",
              kOptionD3DRender,
              isServer: false,
            ),
          ),
      ],
      if (!isWeb && !bind.isCustomClient())
        _OptionCheckBox(
          context,
          'Check for software update on startup',
          kOptionEnableCheckUpdate,
          isServer: false,
        ),
      if (showAutoUpdate)
        _OptionCheckBox(
          context,
          'Auto update',
          kOptionAllowAutoUpdate,
          isServer: true,
        ),
      if (isWindows && !outgoingOnly)
        _OptionCheckBox(
          context,
          'Capture screen using DirectX',
          kOptionDirectxCapture,
        ),
      if (!isWeb && !incomingOnly) ...[
        _OptionCheckBox(
          context,
          'Enable TCP hole punching',
          kOptionEnableTcpPunch,
          isServer: false,
        ),
        _OptionCheckBox(
          context,
          'Enable UDP hole punching',
          kOptionEnableUdpPunch,
          isServer: false,
        ),
        _OptionCheckBox(
          context,
          'Enable IPv6 P2P connection',
          kOptionEnableIpv6Punch,
          isServer: false,
        ),
      ],
      if (!incomingOnly) ...webrtcOptions(context),
      if (!isWeb && !incomingOnly)
        Tooltip(
          message: translate('sync-clipboard-between-sessions-tip'),
          child: _OptionCheckBox(
            context,
            'Sync clipboard between sessions',
            kOptionAllowSyncClipboardBetweenSessions,
            isServer: false,
          ),
        ),
    ];

    // Add client-side wakelock option for desktop platforms
    if (!bind.isIncomingOnly()) {
      children.add(_OptionCheckBox(
        context,
        'keep-awake-during-outgoing-sessions-label',
        kOptionKeepAwakeDuringOutgoingSessions,
        isServer: false,
      ));
    }

    if (!bind.isDisableAccount()) {
      children.add(_OptionCheckBox(
        context,
        'note-at-conn-end-tip',
        kOptionAllowAskForNoteAtEndOfConnection,
        isServer: false,
        optSetter: (key, value) async {
          if (value && !gFFI.userModel.isLogin) {
            final res = await loginDialog();
            if (res != true) return;
          }
          await mainSetLocalBoolOption(key, value);
        },
      ));
    }
    children.add(_OptionCheckBox(
      context,
      'Show monitor switch button on the main toolbar',
      kOptionAllowMonitorSwitchMainToolbar,
      isServer: false,
      update: (enabled) async {
        if (!enabled) {
          await mainSetLocalBoolOption(
              kOptionAllowMonitorSwitchMinToolbar, false);
        }
        if (mounted) setState(() {});
        reloadAllWindows();
        if (enabled) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            final ctx = _minToolbarOptionKey.currentContext;
            if (ctx != null) {
              Scrollable.ensureVisible(
                ctx,
                alignment: 0.5,
                duration: const Duration(milliseconds: 250),
                curve: Curves.easeInOut,
              );
            }
          });
        }
      },
    ));
    if (mainGetLocalBoolOptionSync(kOptionAllowMonitorSwitchMainToolbar)) {
      children.add(KeyedSubtree(
        key: _minToolbarOptionKey,
        child: _OptionCheckBox(
          context,
          'Show on the minimized toolbar',
          kOptionAllowMonitorSwitchMinToolbar,
          isServer: false,
          update: (_) {
            reloadAllWindows();
          },
        ).marginOnly(left: _kOptionLeftMargin * 3),
      ));
    }
    return _Card(title: 'Other', children: children);
  }

  Widget wallpaper() {
    if (bind.isOutgoingOnly()) {
      return const Offstage();
    }

    return futureBuilder(future: () async {
      final support = await bind.mainSupportRemoveWallpaper();
      return support;
    }(), hasData: (data) {
      if (data is bool && data == true) {
        bool value = mainGetBoolOptionSync(kOptionAllowRemoveWallpaper);
        return Row(
          children: [
            Flexible(
              child: _OptionCheckBox(
                context,
                'Remove wallpaper during incoming sessions',
                kOptionAllowRemoveWallpaper,
                update: (bool v) {
                  setState(() {});
                },
              ),
            ),
            if (value)
              _CountDownButton(
                text: 'Test',
                second: 5,
                onPressed: () {
                  bind.mainTestWallpaper(second: 5);
                },
              )
          ],
        );
      }

      return Offstage();
    });
  }

  Widget hwcodec() {
    final hwcodec = bind.mainHasHwcodec();
    final vram = bind.mainHasVram();
    return Offstage(
      offstage: !(hwcodec || vram),
      child: _Card(title: 'Hardware Codec', children: [
        _OptionCheckBox(
          context,
          'Enable hardware codec',
          kOptionEnableHwcodec,
          update: (bool v) {
            if (v) {
              bind.mainCheckHwcodec();
            }
          },
        )
      ]),
    );
  }

  Widget audio(BuildContext context) {
    if (bind.isOutgoingOnly()) {
      return const Offstage();
    }

    builder(List<String> devices, String currentDevice,
        AudioINputSetDevice setDevice) {
      final child = CapyLinkSettingsSelect(
        options: {for (final device in devices) device: device},
        value: currentDevice,
        onChanged: (key) {
          setDevice(key);
          setState(() {});
        },
      );
      if (isDesktop) {
        return CapyLinkSettingsSection(
            title: translate('Audio Input Device'), action: child);
      }
      return _Card(
          title: 'Audio Input Device',
          children: [child.marginOnly(left: _kContentHMargin)]);
    }

    return AudioInput(builder: builder, isCm: false, isVoiceCall: false);
  }

  Widget record(BuildContext context) {
    final showRootDir = isWindows && bind.mainIsInstalled();
    final left = isDesktop ? capyOptionPadding.left : _kContentHMargin;
    Widget directory(String path, bool exists) {
      final label = Text(path, softWrap: true);
      return Expanded(
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: exists
              ? TextButton(
                  style: capyLinkStyle(CapyLinkMenu(context).accent,
                      padding: EdgeInsets.zero),
                  onPressed: () => launchUrl(Uri.file(path)),
                  child: label,
                )
              : label,
        ).marginOnly(left: 10),
      );
    }

    return futureBuilder(future: () async {
      String user_dir = bind.mainVideoSaveDirectory(root: false);
      String root_dir =
          showRootDir ? bind.mainVideoSaveDirectory(root: true) : '';
      bool user_dir_exists = await Directory(user_dir).exists();
      bool root_dir_exists =
          showRootDir ? await Directory(root_dir).exists() : false;
      return {
        'user_dir': user_dir,
        'root_dir': root_dir,
        'user_dir_exists': user_dir_exists,
        'root_dir_exists': root_dir_exists,
      };
    }(), hasData: (data) {
      Map<String, dynamic> map = data as Map<String, dynamic>;
      String user_dir = map['user_dir']!;
      String root_dir = map['root_dir']!;
      bool root_dir_exists = map['root_dir_exists']!;
      bool user_dir_exists = map['user_dir_exists']!;
      return _Card(title: 'Recording', children: [
        if (!bind.isOutgoingOnly())
          _OptionCheckBox(context, 'Automatically record incoming sessions',
              kOptionAllowAutoRecordIncoming),
        if (!bind.isIncomingOnly())
          _OptionCheckBox(context, 'Automatically record outgoing sessions',
              kOptionAllowAutoRecordOutgoing,
              isServer: false),
        if (showRootDir && !bind.isOutgoingOnly())
          Row(
            children: [
              Text(
                  '${translate(bind.isIncomingOnly() ? "Directory" : "Incoming")}:'),
              directory(root_dir, root_dir_exists),
            ],
          ).marginOnly(left: left, right: capyOptionPadding.right),
        if (!(showRootDir && bind.isIncomingOnly()))
          Row(
            children: [
              Text(
                  '${translate((showRootDir && !bind.isOutgoingOnly()) ? "Outgoing" : "Directory")}:'),
              directory(user_dir, user_dir_exists),
              ElevatedButton(
                      onPressed: isOptionFixed(kOptionVideoSaveDirectory)
                          ? null
                          : () async {
                              String? initialDirectory;
                              if (await Directory.fromUri(
                                      Uri.directory(user_dir))
                                  .exists()) {
                                initialDirectory = user_dir;
                              }
                              String? selectedDirectory =
                                  await FilePicker.platform.getDirectoryPath(
                                      initialDirectory: initialDirectory);
                              if (selectedDirectory != null) {
                                await bind.mainSetLocalOption(
                                    key: kOptionVideoSaveDirectory,
                                    value: selectedDirectory);
                                setState(() {});
                              }
                            },
                      child: Text(translate('Change')))
                  .marginOnly(left: 5),
            ],
          ).marginOnly(left: left, right: capyOptionPadding.right),
      ]);
    });
  }

  Widget language() {
    return futureBuilder(
        future: bind.mainGetLangs(),
        hasData: (data) {
          final List<dynamic> langsList = jsonDecode(data);
          return CapyLinkSettingsSelect(
            options: {
              defaultOptionLang: translate('Default'),
              for (final lang in langsList) lang[0]: lang[1],
            },
            value: bind.mainGetLocalOption(key: kCommConfKeyLang),
            onChanged: isOptionFixed(kCommConfKeyLang)
                ? null
                : (key) async {
                    await bind.mainSetLocalOption(
                        key: kCommConfKeyLang, value: key);
                    if (isWeb) reloadCurrentWindow();
                    if (!isWeb) reloadAllWindows();
                    if (!isWeb) bind.mainChangeLanguage(lang: key);
                  },
          ).marginOnly(left: _kContentHMargin);
        });
  }

  // How long an already-connected relay is held back to give the direct WebRTC
  // attempt a chance to win. Show the delay only while WebRTC is enabled.
  List<Widget> webrtcOptions(BuildContext context) {
    final stored = bind.mainGetLocalOption(key: kOptionRelayFallbackDelay);
    final controller = TextEditingController(text: stored);
    // What the field holds against what is saved. Apply is offered only while
    // the two differ, so an untouched field shows no button at all, and neither
    // does one typed back to its saved value or cleared when nothing was saved
    // — the state an "edited" flag alone would still call dirty.
    final typed = RxString(stored);
    final saved = RxString(stored);
    return [
      _OptionCheckBox(
        context,
        'Enable WebRTC P2P connection',
        kOptionEnableWebrtc,
        isServer: false,
        update: (_) => setState(() {}),
      ),
      () {
        final enabled = mainGetLocalBoolOptionSync(kOptionEnableWebrtc);
        final isOptFixed = isOptionFixed(kOptionRelayFallbackDelay);
        return Offstage(
          offstage: !enabled,
          child: Tooltip(
            message: translate('relay-fallback-delay-tip'),
            child: _SubLabeledWidget(
              context,
              'Relay fallback delay in seconds',
              Row(children: [
                SizedBox(
                  width: 95,
                  child: TextField(
                    controller: controller,
                    enabled: enabled && !isOptFixed,
                    style: isDesktop
                        ? Theme.of(context).textTheme.bodyMedium
                        : null,
                    onChanged: (v) => typed.value = v,
                    inputFormatters: [
                      // Seconds, at most one decimal. Clearing the field is
                      // allowed and restores the built-in default.
                      FilteringTextInputFormatter.allow(
                          RegExp(r'^([0-9]|[1-9][0-9])(\.[0-9]?)?$')),
                    ],
                    decoration: InputDecoration(
                      hintText: '2.5',
                      contentPadding: EdgeInsets.symmetric(
                          vertical: isDesktop ? 9 : 12, horizontal: 12),
                    ),
                  ).workaroundFreezeLinuxMint().marginOnly(right: 15),
                ),
                Obx(() => Offstage(
                      offstage: typed.value.trim() == saved.value.trim(),
                      child: ElevatedButton(
                        onPressed: enabled &&
                                !isOptFixed &&
                                !typed.value.trim().endsWith('.') &&
                                double.tryParse(typed.value.trim()) != 0
                            ? () async {
                                final v = controller.text.trim();
                                await bind.mainSetLocalOption(
                                    key: kOptionRelayFallbackDelay, value: v);
                                if (controller.text != v) controller.text = v;
                                typed.value = v;
                                saved.value = v;
                              }
                            : null,
                        child: Text(translate('Apply')),
                      ),
                    ))
              ]),
              enabled: enabled && !isOptFixed,
            ),
          ),
        );
      }(),
    ];
  }
}

class _Safety extends StatefulWidget {
  const _Safety({Key? key}) : super(key: key);

  @override
  State<_Safety> createState() => _SafetyState();
}

class _SafetyState extends State<_Safety> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;
  bool locked = bind.mainIsInstalled();
  final scrollController = ScrollController();

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return SingleChildScrollView(
        controller: scrollController,
        child: Column(
          children: [
            _lock(locked, 'Unlock Security Settings', () {
              locked = false;
              setState(() => {});
            }),
            preventMouseKeyBuilder(
              block: locked,
              child: Column(children: [
                permissions(context),
                password(context),
                tfa(),
                if (!isChangeIdDisabled()) changeId(),
                more(context),
              ]),
            ),
          ],
        )).marginOnly(bottom: _kListViewBottomMargin);
  }

  Widget tfa() {
    final enabled = bind.mainHasValid2FaSync();
    final trusted =
        enabled && mainGetBoolOptionSync(kOptionEnableTrustedDevices);
    void update() {
      if (mounted) setState(() {});
    }

    void toggle(bool value) {
      if (value) {
        change2fa(callback: update);
      } else {
        CommonConfirmDialog(
            gFFI.dialogManager,
            translate('cancel-2fa-confirm-tip'),
            () => change2fa(callback: update));
      }
    }

    final children = [
      if (enabled) ...[
        Tooltip(
          waitDuration: const Duration(milliseconds: 300),
          message: translate('enable-bot-tip'),
          child: CapyLinkSecurityOption(
            label: 'Telegram bot',
            icon: Icons.send_outlined,
            value: bind.mainHasValidBotSync(),
            onChanged: locked
                ? null
                : (value) {
                    if (value) {
                      changeBot(callback: update);
                    } else {
                      CommonConfirmDialog(
                          gFFI.dialogManager,
                          translate('cancel-bot-confirm-tip'),
                          () => changeBot(callback: update));
                    }
                  },
          ),
        ),
        Tooltip(
          waitDuration: const Duration(milliseconds: 300),
          message: translate('enable-trusted-devices-tip'),
          child: _OptionCheckBox(
              context, 'Enable trusted devices', kOptionEnableTrustedDevices,
              switchIcon: Icons.devices_outlined,
              enabled: !locked,
              optSetter: (key, value) async {
                try {
                  await mainSetBoolOption(key, value);
                } catch (error) {
                  showToast(error.toString());
                }
              },
              update: (_) => update()),
        ),
        if (trusted)
          Wrap(
            spacing: 20,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              trustedDeviceExpiration(enabled: !locked, onChanged: update),
              OutlinedButton(
                onPressed: locked ? null : manageTrustedDeviceDialog,
                child: Text(translate('Manage trusted devices')),
              ),
            ],
          ),
      ],
    ];
    if (!isDesktop) {
      return _Card(title: '2FA', children: [
        CapyLinkSecurityOption(
            label: 'enable-2fa-title',
            icon: Icons.security,
            value: enabled,
            onChanged: locked ? null : toggle),
        ...children,
      ]);
    }
    return CapyLinkSettingsSection(
      title: translate('enable-2fa-title'),
      action: Align(
        widthFactor: .66,
        heightFactor: .66,
        child:
            CapyLinkSwitch(value: enabled, onChanged: locked ? null : toggle),
      ).marginOnly(right: capyOptionPadding.right),
      children: children,
    );
  }

  Widget changeId() {
    return ChangeNotifierProvider.value(
        value: gFFI.serverModel,
        child: Consumer<ServerModel>(builder: (context, model, child) {
          final enabled = !locked && model.connectStatus > 0;
          if (isDesktop) {
            return CapyLinkSettingsSection(
              title: translate('ID'),
              action: OutlinedButton(
                onPressed: enabled ? changeIdDialog : null,
                child: Text(translate('Change ID')),
              ),
            );
          }
          return _Card(title: 'ID', children: [
            _Button('Change ID', changeIdDialog, enabled: enabled),
          ]);
        }));
  }

  Widget permissions(BuildContext context) {
    final mode = bind.mainGetOptionSync(key: kOptionAccessMode);
    final forcedValue = switch (mode) {
      'full' => true,
      'view' => false,
      _ => null,
    };
    final select = CapyLinkSettingsSelect(
      options: {
        defaultOptionAccessMode: translate('Custom'),
        'full': translate('Full Access'),
        'view': translate('Screen Share'),
      },
      value: mode,
      onChanged: locked || isOptionFixed(kOptionAccessMode)
          ? null
          : (mode) async {
              await bind.mainSetOption(key: kOptionAccessMode, value: mode);
              if (mounted) setState(() {});
            },
    );
    final permissions = [
      ('Enable keyboard/mouse', kOptionEnableKeyboard, Icons.keyboard_outlined),
      if (isWindows)
        (
          'Enable remote printer',
          kOptionEnableRemotePrinter,
          Icons.print_outlined
        ),
      (
        'Enable clipboard',
        kOptionEnableClipboard,
        Icons.content_paste_outlined
      ),
      (
        'Enable file transfer',
        kOptionEnableFileTransfer,
        Icons.folder_open_rounded
      ),
      ('Enable audio', kOptionEnableAudio, Icons.volume_up_outlined),
      ('Enable camera', kOptionEnableCamera, Icons.videocam_outlined),
      ('Enable terminal', kOptionEnableTerminal, Icons.terminal_rounded),
      ('Enable TCP tunneling', kOptionEnableTunnel, Icons.swap_horiz_rounded),
      (
        'Enable remote restart',
        kOptionEnableRemoteRestart,
        Icons.restart_alt_rounded
      ),
      (
        'Enable recording session',
        kOptionEnableRecordSession,
        Icons.fiber_manual_record_outlined
      ),
      if (isWindows)
        (
          'Enable blocking user input',
          kOptionEnableBlockInput,
          Icons.block_rounded
        ),
      if (bind.mainSupportedPrivacyModeImpls() != '[]')
        (
          'Enable privacy mode',
          kOptionEnablePrivacyMode,
          Icons.visibility_off_outlined
        ),
      (
        'Enable remote configuration modification',
        kOptionAllowRemoteConfigModification,
        Icons.tune_rounded
      ),
    ];
    final rows = [
      for (final (label, key, icon) in permissions)
        _OptionCheckBox(context, label, key,
            switchIcon: icon, enabled: !locked, fakeValue: forcedValue),
    ];
    if (!isDesktop) {
      return _Card(title: 'Permissions', children: [
        select.marginOnly(left: _kContentHMargin),
        ...rows,
      ]);
    }
    return CapyLinkSettingsSection(
      title: translate('Permissions'),
      action: select,
      children: [
        LayoutBuilder(builder: (context, size) {
          final gap = 40.0 - capyOptionPadding.horizontal;
          return Wrap(
            spacing: gap,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final row in rows)
                SizedBox(width: (size.maxWidth - gap) / 2, child: row),
            ],
          );
        }),
      ],
    );
  }

  Widget password(BuildContext context) {
    return ChangeNotifierProvider.value(
      value: gFFI.serverModel,
      child: Consumer<ServerModel>(builder: (context, model, child) {
        final temporary =
            !locked && model.verificationMethod != kUsePermanentPassword;
        final permanent =
            !locked && model.verificationMethod != kUseTemporaryPassword;
        final select = CapyLinkSettingsSelect(
          options: {
            'password': translate('Accept sessions via password'),
            'click': translate('Accept sessions via click'),
            defaultOptionApproveMode: translate('Accept sessions via both'),
          },
          value: ['password', 'click'].contains(model.approveMode)
              ? model.approveMode
              : defaultOptionApproveMode,
          onChanged: locked || isOptionFixed(kOptionApproveMode)
              ? null
              : (value) async {
                  await model.setApproveMode(value);
                  await model.updatePasswordModel();
                },
        );

        Future<void> choosePassword(String method) async {
          Future<void> save() async {
            await model.setVerificationMethod(method);
            await model.updatePasswordModel();
          }

          if (method == kUsePermanentPassword &&
              !isChangePermanentPasswordDisabled() &&
              await bind.mainGetCommon(key: 'permanent-password-set') !=
                  'true') {
            setPasswordDialog(notEmptyCallback: save);
          } else {
            await save();
          }
        }

        final children = <Widget>[
          if (model.approveMode != 'click') ...[
            Wrap(spacing: 20, children: [
              for (final (key, label) in const [
                (kUseTemporaryPassword, 'Use one-time password'),
                (kUsePermanentPassword, 'Use permanent password'),
                (kUseBothPasswords, 'Use both passwords'),
              ])
                _Radio(context,
                    value: key,
                    groupValue: model.verificationMethod,
                    label: label,
                    inline: isDesktop,
                    onChanged:
                        locked || isOptionFixed(kOptionVerificationMethod)
                            ? null
                            : choosePassword),
            ]),
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 18,
              runSpacing: 4,
              children: [
                Text(translate('One-time password length'),
                    style: TextStyle(
                        color: disabledTextColor(context, temporary))),
                for (final length in const ['6', '8', '10'])
                  _Radio<String>(context,
                      value: length,
                      groupValue: model.temporaryPasswordLength,
                      label: length,
                      inline: true,
                      onChanged: !temporary ||
                              isOptionFixed('temporary-password-length')
                          ? null
                          : (value) async {
                              await model.setTemporaryPasswordLength(value);
                              await model.updatePasswordModel();
                            }),
              ],
            ),
            CapyLinkSecurityOption(
              label: 'Numeric one-time password',
              icon: Icons.pin_outlined,
              value: model.allowNumericOneTimePassword,
              onChanged: !temporary ||
                      isOptionFixed(kOptionAllowNumericOneTimePassword)
                  ? null
                  : (_) async {
                      await model.switchAllowNumericOneTimePassword();
                      await model.updatePasswordModel();
                    },
            ),
            if (!isChangePermanentPasswordDisabled())
              OutlinedButton(
                onPressed: permanent ? setPasswordDialog : null,
                child: Text(translate('Set permanent password')),
              ),
          ],
        ];
        if (isDesktop) {
          return CapyLinkSettingsSection(
            title: translate('Password'),
            action: select,
            children: children,
          );
        }
        return _Card(title: 'Password', children: [
          select.marginOnly(left: _kContentHMargin),
          ...children,
        ]);
      }),
    );
  }

  Widget more(BuildContext context) {
    final installed = bind.mainIsInstalled();
    void update() {
      if (mounted) setState(() {});
    }

    Widget whitelist({required bool byId}) {
      final active = byId ? idWhitelistNotEmpty() : whitelistNotEmpty();
      final fixed = isOptionFixed(byId ? kOptionIdWhitelist : kOptionWhitelist);
      void open() {
        if (byId) {
          changeIdWhiteList(callback: update);
        } else {
          changeWhiteList(callback: update);
        }
      }

      final row = CapyLinkSecurityOption(
        label: byId ? 'Use ID whitelisting' : 'Use IP Whitelisting',
        icon: byId ? Icons.badge_outlined : Icons.shield_outlined,
        warning: active,
        value: active,
        onChanged: locked || fixed ? null : (_) => open(),
      );
      return Tooltip(
        message: translate(byId ? 'id_whitelist_tip' : 'whitelist_tip'),
        child: fixed && !locked
            ? InkWell(
                mouseCursor: SystemMouseCursors.click,
                onTap: open,
                child: IgnorePointer(child: row),
              )
            : row,
      );
    }

    return _Card(title: isDesktop ? 'Other' : 'Security', children: [
      if (isWindows && installed)
        CapyLinkSecurityOption(
          label: 'Enable RDP session sharing',
          icon: Icons.desktop_windows_outlined,
          value: bind.mainIsShareRdp(),
          onChanged: locked
              ? null
              : (value) async {
                  await bind.mainSetShareRdp(enable: value);
                  update();
                },
        ),
      _OptionCheckBox(context, 'Deny LAN discovery', kOptionEnableLanDiscovery,
          switchIcon: Icons.lan_outlined, reverse: true, enabled: !locked),
      _OptionCheckBox(context, 'Enable direct IP access', kOptionDirectServer,
          switchIcon: Icons.link_rounded,
          update: (_) => update(),
          enabled: !locked),
      if (mainGetBoolOptionSync(kOptionDirectServer))
        CapyLinkSecurityNumber(
          key: const ValueKey(kOptionDirectAccessPort),
          label: 'Port',
          option: kOptionDirectAccessPort,
          hint: '21118',
          enabled: !locked && !isOptionFixed(kOptionDirectAccessPort),
        ),
      whitelist(byId: false),
      whitelist(byId: true),
      _OptionCheckBox(
          context, 'auto_disconnect_option_tip', kOptionAllowAutoDisconnect,
          switchIcon: Icons.timer_outlined,
          update: (_) => update(),
          enabled: !locked),
      if (mainGetBoolOptionSync(kOptionAllowAutoDisconnect))
        CapyLinkSecurityNumber(
          key: const ValueKey(kOptionAutoDisconnectTimeout),
          label: 'Timeout in minutes',
          option: kOptionAutoDisconnectTimeout,
          hint: '10',
          enabled: !locked && !isOptionFixed(kOptionAutoDisconnectTimeout),
        ),
      _OptionCheckBox(context, 'keep-awake-during-incoming-sessions-label',
          kOptionKeepAwakeDuringIncomingSessions,
          switchIcon: Icons.wb_sunny_outlined, enabled: !locked),
      if (installed)
        _OptionCheckBox(context, 'allow-only-conn-window-open-tip',
            'allow-only-conn-window-open',
            switchIcon: Icons.web_asset_rounded, enabled: !locked),
      if (installed && !isUnlockPinDisabled())
        CapyLinkSecurityOption(
          label: 'Unlock with PIN',
          icon: Icons.lock_outline_rounded,
          value: bind.mainGetUnlockPin().isNotEmpty,
          onChanged: locked
              ? null
              : (_) => changeUnlockPinDialog(bind.mainGetUnlockPin(), update),
        ),
    ]);
  }

  Widget hide_cm(bool enabled) {
    return ChangeNotifierProvider.value(
        value: gFFI.serverModel,
        child: Consumer<ServerModel>(builder: (context, model, child) {
          final enableHideCm = model.approveMode == 'password' &&
              model.verificationMethod == kUsePermanentPassword;
          onHideCmChanged(bool? b) {
            if (b != null) {
              bind.mainSetOption(
                  key: 'allow-hide-cm', value: bool2option('allow-hide-cm', b));
            }
          }

          return Tooltip(
              message: enableHideCm ? "" : translate('hide_cm_tip'),
              child: GestureDetector(
                onTap:
                    enableHideCm ? () => onHideCmChanged(!model.hideCm) : null,
                child: Row(
                  children: [
                    Checkbox(
                            value: model.hideCm,
                            onChanged: enabled && enableHideCm
                                ? onHideCmChanged
                                : null)
                        .marginOnly(right: 5),
                    Expanded(
                      child: Text(
                        translate('Hide connection management window'),
                        style: TextStyle(
                            color: disabledTextColor(
                                context, enabled && enableHideCm)),
                      ),
                    ),
                  ],
                ),
              ));
        }));
  }
}

class _Network extends StatefulWidget {
  const _Network({Key? key}) : super(key: key);

  @override
  State<_Network> createState() => _NetworkState();
}

class _NetworkState extends State<_Network> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;
  bool locked = !isWeb && bind.mainIsInstalled();

  final scrollController = ScrollController();

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return ListView(controller: scrollController, children: [
      _lock(locked, 'Unlock Network Settings', () {
        locked = false;
        setState(() => {});
      }),
      preventMouseKeyBuilder(block: locked, child: network(context)),
    ]).marginOnly(bottom: _kListViewBottomMargin);
  }

  Widget network(BuildContext context) {
    final hideServer =
        bind.mainGetBuildinOption(key: kOptionHideServerSetting) == 'Y';
    final hideProxy =
        isWeb || bind.mainGetBuildinOption(key: kOptionHideProxySetting) == 'Y';
    final hideWebSocket = isWeb ||
        bind.mainGetBuildinOption(key: kOptionHideWebSocketSetting) == 'Y';

    if (hideServer && hideProxy && hideWebSocket) {
      return Offstage();
    }

    Widget configure(IconData icon, String title, VoidCallback open) {
      final theme = Theme.of(context);
      return ListTile(
        enabled: !locked,
        onTap: locked ? null : open,
        leading: Icon(icon, size: 19),
        iconColor: theme.brightness == Brightness.dark
            ? Colors.white60
            : const Color(0xff677283),
        title: Text(translate(title),
            style: theme.textTheme.bodyMedium
                ?.copyWith(color: locked ? theme.disabledColor : null)),
        trailing: isDesktop
            ? const SizedBox(
                width: 40, child: Icon(Icons.chevron_right_rounded, size: 20))
            : null,
        shape: const RoundedRectangleBorder(borderRadius: capyButtonCorners),
        hoverColor: isDesktop ? CapyLinkMenu(context).highlight : null,
        contentPadding: isDesktop ? capyOptionPadding : null,
        visualDensity:
            isDesktop ? theme.visualDensity.copyWith(horizontal: 0) : null,
        horizontalTitleGap: 10,
        minLeadingWidth: 0,
      );
    }

    Widget connection(IconData icon, String label, String tip, String key) {
      final udp = key == kOptionDisableUdp;
      return CapyLinkSecurityOption(
        contentPadding:
            isDesktop ? null : const EdgeInsetsDirectional.only(start: 8),
        label: label,
        icon: icon,
        description: translate(tip),
        tooltip: key == kOptionAllowInsecureTLSFallback
            ? null
            : translate('server-oss-not-support-tip'),
        value: udp
            ? bind.mainGetOptionSync(key: key) == 'Y'
            : mainGetBoolOptionSync(key),
        onChanged: locked || isOptionFixed(key)
            ? null
            : (value) async {
                if (udp) {
                  await bind.mainSetOption(key: key, value: value ? 'Y' : 'N');
                } else {
                  await mainSetBoolOption(key, value);
                }
                if (mounted) setState(() {});
              },
      );
    }

    return Column(children: [
      if (!hideServer || !hideProxy)
        _Card(title: isDesktop ? 'Server' : 'Network', children: [
          if (!hideServer)
            configure(Icons.dns_outlined, 'ID/Relay Server',
                () => showServerSettings(gFFI.dialogManager, setState)),
          if (!hideProxy)
            configure(Icons.network_ping_outlined, 'Socks5/Http(s) Proxy',
                changeSocks5Proxy),
        ]),
      if (!isWeb)
        _Card(title: 'Connection', children: [
          if (!hideWebSocket)
            connection(Icons.web_asset_outlined, 'Use WebSocket',
                'websocket_tip', kOptionAllowWebSocket),
          connection(
              Icons.lock_open_outlined,
              'Allow insecure TLS fallback',
              'allow-insecure-tls-fallback-tip',
              kOptionAllowInsecureTLSFallback),
          if (!bind.isOutgoingOnly())
            connection(Icons.lan_outlined, 'Disable UDP', 'disable-udp-tip',
                kOptionDisableUdp),
        ]),
    ]);
  }
}

bool shouldShowKeyboardModeSetting() {
  if (isWeb) return true;
  final supportedInputSources = bind.mainSupportedInputSource();
  if (supportedInputSources.isEmpty) return false;
  try {
    final sources = jsonDecode(supportedInputSources);
    return sources is List &&
        sources.any((source) =>
            source is List &&
            source.isNotEmpty &&
            source.first != 'Input source 2');
  } on FormatException catch (e) {
    debugPrint('Failed to decode supported input sources: $e');
    return false;
  }
}

class _Display extends StatefulWidget {
  const _Display({Key? key}) : super(key: key);

  @override
  State<_Display> createState() => _DisplayState();
}

class _DisplayState extends State<_Display> {
  @override
  Widget build(BuildContext context) {
    final scrollController = ScrollController();
    return ListView(controller: scrollController, children: [
      defaultChoice('Default View Style', kOptionViewStyle, {
        kRemoteViewStyleOriginal: 'Scale original',
        kRemoteViewStyleAdaptive: 'Scale adaptive',
      }),
      defaultChoice('Default Scroll Style', kOptionScrollStyle, {
        kRemoteScrollStyleAuto: 'ScrollAuto',
        kRemoteScrollStyleBar: 'Scrollbar',
        if (!isWeb) kRemoteScrollStyleEdge: 'ScrollEdge',
      }),
      defaultChoice('Default Image Quality', kOptionImageQuality, {
        kRemoteImageQualityBest: 'Good image quality',
        kRemoteImageQualityBalanced: 'Balanced',
        kRemoteImageQualityLow: 'Optimize reaction time',
        kRemoteImageQualityCustom: 'Custom',
      }),
      codec(),
      if (isDesktop) trackpadSpeed(context),
      if (shouldShowKeyboardModeSetting())
        defaultChoice('Keyboard mode', kOptionKeyboardMode, {
          kKeyMapMode: 'Map mode',
          kKeyTranslateMode: 'Translate mode',
          kKeyLegacyMode: 'Legacy mode',
        }),
      if (!isWeb) privacyModeImpl(),
      other(context),
    ]).marginOnly(bottom: _kListViewBottomMargin);
  }

  Widget defaultChoice(String title, String key, Map<String, String> options) {
    final value = bind.mainGetUserDefaultOption(key: key);
    final fixed = isOptionFixed(key);
    onChanged(String value) async {
      await bind.mainSetUserDefaultOption(key: key, value: value);
      if (mounted) setState(() {});
    }

    final children = <Widget>[
      if (key == kOptionImageQuality && value == kRemoteImageQualityCustom)
        customImageQualitySetting(),
      if (!isWeb &&
          key == kOptionScrollStyle &&
          value == kRemoteScrollStyleEdge)
        EdgeThicknessControl(
          value: double.tryParse(bind.mainGetUserDefaultOption(
                  key: kOptionEdgeScrollEdgeThickness)) ??
              100.0,
          onChanged: isOptionFixed(kOptionEdgeScrollEdgeThickness)
              ? null
              : (value) async {
                  await bind.mainSetUserDefaultOption(
                      key: kOptionEdgeScrollEdgeThickness,
                      value: value.round().toString());
                  if (mounted) setState(() {});
                },
        ),
    ];
    return choice(title, options, value, fixed ? null : onChanged,
        dropdown: key == kOptionKeyboardMode, children: children);
  }

  Widget choice(String title, Map<String, String> options, String value,
      ValueChanged<String>? onChanged,
      {bool dropdown = false, List<Widget> children = const []}) {
    if (dropdown || (isDesktop && options.length > 3)) {
      final select = CapyLinkSettingsSelect(
        options: options.map((key, label) => MapEntry(key, translate(label))),
        value: value,
        onChanged: onChanged,
      );
      if (isDesktop) {
        return CapyLinkSettingsSection(
            title: translate(title), action: select, children: children);
      }
      return _Card(title: title, children: [
        select.marginOnly(left: _kContentHMargin),
        ...children,
      ]);
    }
    final radios = [
      for (final option in options.entries)
        _Radio(context,
            value: option.key,
            groupValue: value,
            label: option.value,
            inline: isDesktop,
            onChanged: onChanged),
    ];
    return _Card(title: title, children: [
      if (isDesktop) Wrap(spacing: 24, children: radios) else ...radios,
      ...children,
    ]);
  }

  Widget trackpadSpeed(BuildContext context) {
    final initSpeed =
        (int.tryParse(bind.mainGetUserDefaultOption(key: kKeyTrackpadSpeed)) ??
            kDefaultTrackpadSpeed);
    final curSpeed = SimpleWrapper(initSpeed);
    void onDebouncer(int v) {
      bind.mainSetUserDefaultOption(
          key: kKeyTrackpadSpeed, value: v.toString());
      // It's better to notify all sessions that the default speed is changed.
      // But it may also be ok to take effect in the next connection.
    }

    return _Card(title: 'Default trackpad speed', children: [
      TrackpadSpeedWidget(
        value: curSpeed,
        onDebouncer: onDebouncer,
      ),
    ]);
  }

  Widget codec() {
    final options = {'auto': 'Auto', 'vp8': 'VP8', 'vp9': 'VP9', 'av1': 'AV1'};
    try {
      final Map supported = jsonDecode(bind.mainSupportedHwdecodings());
      if (supported['h264'] == true) options['h264'] = 'H264';
      if (supported['h265'] == true) options['h265'] = 'H265';
    } catch (e) {
      debugPrint("failed to parse supported hwdecodings, err=$e");
    }
    return defaultChoice('Default Codec', kOptionCodecPreference, options);
  }

  Widget privacyModeImpl() {
    final supportedPrivacyModeImpls = bind.mainSupportedPrivacyModeImpls();
    late final List<dynamic> privacyModeImpls;
    try {
      privacyModeImpls = jsonDecode(supportedPrivacyModeImpls);
    } catch (e) {
      debugPrint('failed to parse supported privacy mode impls, err=$e');
      return Offstage();
    }
    if (privacyModeImpls.length < 2) {
      return Offstage();
    }

    final key = 'privacy-mode-impl-key';
    onChanged(String value) async {
      await bind.mainSetOption(key: key, value: value);
      if (mounted) setState(() {});
    }

    String groupValue = bind.mainGetOptionSync(key: key);
    if (groupValue.isEmpty) {
      groupValue = bind.mainDefaultPrivacyModeImpl();
    }
    return choice(
        'Privacy mode',
        {
          for (final impl in privacyModeImpls)
            impl[0] as String: impl[1] as String,
        },
        groupValue,
        onChanged);
  }

  Widget otherRow(String label, String key) {
    final value = getOtherDefaultSettingOption(key) == 'Y';
    final isOptFixed = isOtherDefaultSettingReadOnly(key);
    onChanged(bool b) async {
      await setOtherDefaultSettingOption(
        key,
        b ? 'Y' : (key == kOptionEnableFileCopyPaste ? 'N' : defaultOptionNo),
      );
      if (mounted) setState(() {});
    }

    if (isDesktop) {
      return CapyLinkSecurityOption(
        label: label,
        value: value,
        onChanged: isOptFixed ? null : onChanged,
      );
    }
    return GestureDetector(
        child: Row(
          children: [
            Checkbox(
                    value: value,
                    onChanged: isOptFixed ? null : (_) => onChanged(!value))
                .marginOnly(right: 5),
            Expanded(
              child: Text(translate(label)),
            )
          ],
        ).marginOnly(left: _kOptionLeftMargin),
        onTap: isOptFixed ? null : () => onChanged(!value));
  }

  Widget other(BuildContext context) {
    final children =
        otherDefaultSettings().map((e) => otherRow(e.$1, e.$2)).toList();
    return _Card(title: 'Other Default Options', children: children);
  }
}

class _Account extends StatefulWidget {
  const _Account({Key? key}) : super(key: key);

  @override
  State<_Account> createState() => _AccountState();
}

class _AccountState extends State<_Account> {
  @override
  Widget build(BuildContext context) {
    if (isDesktop) {
      return Obx(() {
        final user = gFFI.userModel;
        return CapyLinkAccount(
          key: ValueKey(user.email.value),
          email: user.email.value,
          name: user.displayLabel,
          avatar: user.isLogin ? _buildUserAvatar() : null,
          onLogin: loginDialog,
          onLogout: logOutConfirmDialog,
        );
      });
    }
    final scrollController = ScrollController();
    return ListView(
      controller: scrollController,
      children: [
        _Card(title: 'Account', children: [accountAction(), useInfo()]),
      ],
    ).marginOnly(bottom: _kListViewBottomMargin);
  }

  Widget accountAction() {
    return Obx(() => _Button(
        gFFI.userModel.email.value.isEmpty
            ? 'Login'
            : '${translate('Logout')} (${gFFI.userModel.displayLabel})',
        () => {
              gFFI.userModel.email.value.isEmpty
                  ? loginDialog()
                  : logOutConfirmDialog()
            }));
  }

  Widget useInfo() {
    return Obx(() => Offstage(
          offstage: gFFI.userModel.email.value.isEmpty,
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Builder(builder: (context) {
              final avatarWidget = _buildUserAvatar();
              return Row(
                children: [
                  if (avatarWidget != null) avatarWidget,
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          gFFI.userModel.displayLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        SelectionArea(
                          child: Text(
                            gFFI.userModel.email.value,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              color:
                                  Theme.of(context).textTheme.bodySmall?.color,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              );
            }),
          ),
        )).marginOnly(left: 18, top: 16);
  }

  Widget? _buildUserAvatar() {
    // Resolve relative avatar path at display time
    final avatar =
        bind.mainResolveAvatarUrl(avatar: gFFI.userModel.avatar.value);
    final size = isDesktop ? 62.0 : 44.0;
    final palette = CapyLinkMenu(context);
    return buildAvatarWidget(
      avatar: avatar,
      size: size,
      fallback: CircleAvatar(
        radius: size / 2,
        backgroundColor: isDesktop
            ? palette.highlight
            : str2color(gFFI.userModel.email.value, 0xAF),
        child: Text(
            gFFI.userModel.displayLabel.isEmpty
                ? '?'
                : gFFI.userModel.displayLabel.characters.first.toUpperCase(),
            style: isDesktop
                ? Theme.of(context).textTheme.headlineMedium?.copyWith(
                    color: palette.accent, fontWeight: FontWeight.w600)
                : null),
      ),
    );
  }
}

class _Checkbox extends StatefulWidget {
  final String label;
  final bool Function() getValue;
  final Future<void> Function(bool) setValue;

  const _Checkbox(
      {Key? key,
      required this.label,
      required this.getValue,
      required this.setValue})
      : super(key: key);

  @override
  State<_Checkbox> createState() => _CheckboxState();
}

class _CheckboxState extends State<_Checkbox> {
  var value = false;

  @override
  initState() {
    super.initState();
    value = widget.getValue();
  }

  @override
  Widget build(BuildContext context) {
    onChanged(bool b) async {
      await widget.setValue(b);
      setState(() {
        value = widget.getValue();
      });
    }

    return GestureDetector(
      child: Row(
        children: [
          Checkbox(
            value: value,
            onChanged: (_) => onChanged(!value),
          ).marginOnly(right: 5),
          Expanded(
            child: Text(translate(widget.label)),
          )
        ],
      ).marginOnly(left: _kOptionLeftMargin),
      onTap: () => onChanged(!value),
    );
  }
}

class _Printer extends StatefulWidget {
  const _Printer({super.key});

  @override
  State<_Printer> createState() => __PrinterState();
}

class __PrinterState extends State<_Printer> {
  final failedMsg = ''.obs;

  @override
  void initState() {
    super.initState();
    platformFFI.registerEventHandler(
        'install-printer-res', 'install-printer-res', (evt) async {
      if (!mounted) return;
      if (evt['success'] == true) {
        setState(() {});
      } else {
        failedMsg.value = evt['msg'] as String;
      }
    }, replace: true);
  }

  @override
  void dispose() {
    platformFFI.unregisterEventHandler(
        'install-printer-res', 'install-printer-res');
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scrollController = ScrollController();
    return ListView(controller: scrollController, children: [
      outgoing(context),
      incoming(context),
    ]).marginOnly(bottom: _kListViewBottomMargin);
  }

  Widget outgoing(BuildContext context) {
    final isSupportPrinterDriver =
        bind.mainGetCommonSync(key: 'is-support-printer-driver') == 'true';

    Widget tipOsNotSupported() {
      return Align(
        alignment: Alignment.topLeft,
        child: Text(translate('printer-os-requirement-tip')),
      ).marginOnly(left: _kContentHMargin);
    }

    Widget tipClientNotInstalled() {
      return Align(
        alignment: Alignment.topLeft,
        child:
            Text(translate('printer-requires-installed-{$appName}-client-tip')),
      ).marginOnly(left: _kContentHMargin);
    }

    Widget tipPrinterNotInstalled() {
      return Column(children: [
        Obx(
          () => failedMsg.value.isNotEmpty
              ? Offstage()
              : Align(
                  alignment: Alignment.topLeft,
                  child: Text(translate('printer-{$appName}-not-installed-tip'))
                      .marginOnly(bottom: 10.0),
                ),
        ),
        Obx(
          () => failedMsg.value.isEmpty
              ? Offstage()
              : Align(
                  alignment: Alignment.topLeft,
                  child: Text(failedMsg.value,
                          style: DefaultTextStyle.of(context)
                              .style
                              .copyWith(color: Colors.red))
                      .marginOnly(bottom: 10.0)),
        ),
        _Button('Install {$appName} Printer', () {
          failedMsg.value = '';
          bind.mainSetCommon(key: 'install-printer', value: '');
        })
      ]).marginOnly(left: _kContentHMargin, bottom: 2.0);
    }

    Widget tipReady() {
      return Align(
        alignment: Alignment.topLeft,
        child: Text(translate('printer-{$appName}-ready-tip')),
      ).marginOnly(left: _kContentHMargin);
    }

    final installed = bind.mainIsInstalled();
    // `is-printer-installed` may fail, but it's rare case.
    // Add additional error message here if it's really needed.
    final isPrinterInstalled =
        bind.mainGetCommonSync(key: 'is-printer-installed') == 'true';

    final List<Widget> children = [];
    if (!isSupportPrinterDriver) {
      children.add(tipOsNotSupported());
    } else {
      children.addAll([
        if (!installed) tipClientNotInstalled(),
        if (installed && !isPrinterInstalled) tipPrinterNotInstalled(),
        if (installed && isPrinterInstalled) tipReady()
      ]);
    }
    return _Card(title: 'Outgoing Print Jobs', children: children);
  }

  Widget incoming(BuildContext context) {
    final printerOptions = PrinterOptions.load();
    final names = printerOptions.printerNames;
    final selected = printerOptions.action == kValuePrinterIncomingJobSelected;

    onRadioChanged(String value) async {
      // Store the displayed printer before enabling the mode, or load() will
      // revert to the default printer when no valid selection was saved.
      if (value == kValuePrinterIncomingJobSelected &&
          !names.contains(printerOptions.printerName)) {
        await bind.mainSetLocalOption(
            key: kKeyPrinterSelected, value: names.first);
      }
      await bind.mainSetLocalOption(
          key: kKeyPrinterIncomingJobAction, value: value);
      if (mounted) setState(() {});
    }

    return _Card(title: 'Incoming Print Jobs', children: [
      _Radio(context,
          value: kValuePrinterIncomingJobDismiss,
          groupValue: printerOptions.action,
          label: 'Dismiss',
          onChanged: onRadioChanged),
      _Radio(context,
          value: kValuePrinterIncomingJobDefault,
          groupValue: printerOptions.action,
          label: 'use-the-default-printer-tip',
          onChanged: onRadioChanged),
      Row(children: [
        Expanded(
          child: _Radio(context,
              value: kValuePrinterIncomingJobSelected,
              groupValue: printerOptions.action,
              label: 'use-the-selected-printer-tip',
              onChanged: names.isEmpty ? null : onRadioChanged),
        ),
        if (names.isNotEmpty)
          Expanded(
            child: CapyLinkSettingsSelect(
              options: {for (final name in names) name: name},
              value: printerOptions.printerName,
              onChanged: selected
                  ? (value) async {
                      await bind.mainSetLocalOption(
                          key: kKeyPrinterSelected, value: value);
                      if (mounted) setState(() {});
                    }
                  : null,
            ),
          ),
      ]),
      _OptionCheckBox(
        context,
        'auto-print-tip',
        kKeyPrinterAllowAutoPrint,
        isServer: false,
        enabled: printerOptions.action != kValuePrinterIncomingJobDismiss,
      )
    ]);
  }
}

class _About extends StatefulWidget {
  const _About({Key? key}) : super(key: key);

  @override
  State<_About> createState() => _AboutState();
}

class _AboutState extends State<_About> {
  @override
  Widget build(BuildContext context) {
    return futureBuilder(future: () async {
      final license = await bind.mainGetLicense();
      return {
        'license': license,
        'details': {
          'Version': await bind.mainGetVersion(),
          'Build Date': await bind.mainGetBuildDate(),
          if (!isWeb) 'Fingerprint': await bind.mainGetFingerprint(),
          'ID': await bind.mainGetMyId(),
        },
      };
    }(), hasData: (data) {
      final details = data['details'] as Map<String, String>;
      final notice =
          'Copyright © ${DateTime.now().year} Purslane Tech Pte. Ltd.\n${data['license']}'
              .trimRight();
      final linkStyle = capyLinkStyle(CapyLinkMenu(context).accent,
          padding: const EdgeInsets.symmetric(vertical: 10));
      final links = [
        for (final link in const {
          'Privacy Statement': 'https://rustdesk.com/privacy.html',
          'Website': 'https://rustdesk.com',
        }.entries)
          if (isDesktop)
            TextButton(
              style: linkStyle,
              onPressed: () => launchUrlString(link.value),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Flexible(child: Text(translate(link.key))),
                const SizedBox(width: 4),
                const Icon(Icons.open_in_new_rounded, size: 15),
              ]),
            )
          else
            InkWell(
              mouseCursor: SystemMouseCursors.click,
              onTap: () => launchUrlString(link.value),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Text(translate(link.key),
                    style:
                        const TextStyle(decoration: TextDecoration.underline)),
              ),
            ),
      ];
      return SingleChildScrollView(
        controller: ScrollController(),
        child: isDesktop
            ? CapyLinkAbout(details: details, links: links, notice: notice)
            : _Card(title: 'About capylink', children: [
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const SizedBox(height: 8),
                  for (final entry in details.entries)
                    SelectionArea(
                        child: Text('${translate(entry.key)}: ${entry.value}')
                            .marginSymmetric(vertical: 4)),
                  ...links,
                  Container(
                    width: double.infinity,
                    color: const Color(0xFF2c8cff),
                    padding:
                        const EdgeInsets.symmetric(vertical: 24, horizontal: 8),
                    child: SelectionArea(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(notice,
                                style: const TextStyle(color: Colors.white)),
                            Text(translate('Slogan_tip'),
                                style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w800)),
                          ]),
                    ),
                  ).marginSymmetric(vertical: 4),
                ]).marginOnly(left: _kContentHMargin)
              ]),
      );
    });
  }
}

//#endregion

//#region components

// ignore: non_constant_identifier_names
Widget _Card(
    {required String title,
    required List<Widget> children,
    List<Widget>? title_suffix}) {
  if (isDesktop) {
    return CapyLinkSettingsSection(
      title: title == 'Network' ? '' : translate(title),
      suffix: title_suffix,
      children: children,
    );
  }
  return Row(
    children: [
      Flexible(
        child: SizedBox(
          width: _kCardFixedWidth,
          child: Card(
            child: Column(
              children: [
                Row(
                  children: [
                    Expanded(
                        child: Text(
                      translate(title),
                      textAlign: TextAlign.start,
                      style: const TextStyle(
                        fontSize: _kTitleFontSize,
                      ),
                    )),
                    ...?title_suffix
                  ],
                ).marginOnly(left: _kContentHMargin, top: 10, bottom: 10),
                ...children
                    .map((e) => e.marginOnly(top: 4, right: _kContentHMargin)),
              ],
            ).marginOnly(bottom: 10),
          ).marginOnly(left: _kContentHMargin, top: 15),
        ),
      ),
    ],
  );
}

// ignore: non_constant_identifier_names
Widget _OptionCheckBox(
  BuildContext context,
  String label,
  String key, {
  Function(bool)? update,
  bool reverse = false,
  bool enabled = true,
  Icon? checkedIcon,
  bool? fakeValue,
  bool isServer = true,
  bool Function()? optGetter,
  Future<void> Function(String, bool)? optSetter,
  // Optional widget rendered between the label and the trailing space.
  Widget? trailing,
  IconData? switchIcon,
}) {
  getOpt() => optGetter != null
      ? optGetter()
      : (isServer
          ? mainGetBoolOptionSync(key)
          : mainGetLocalBoolOptionSync(key));
  bool value = getOpt();
  final isOptFixed = isOptionFixed(key);
  if (reverse) value = !value;
  var ref = value.obs;
  onChanged(option) async {
    if (option != null) {
      if (reverse) option = !option;
      final setter =
          optSetter ?? (isServer ? mainSetBoolOption : mainSetLocalBoolOption);
      await setter(key, option);
      final readOption = getOpt();
      if (reverse) {
        ref.value = !readOption;
      } else {
        ref.value = readOption;
      }
      update?.call(readOption);
    }
  }

  if (fakeValue != null) {
    ref.value = fakeValue;
    enabled = false;
  }

  if (isDesktop) {
    return Obx(() => CapyLinkSecurityOption(
          label: label,
          icon: switchIcon,
          trailing: trailing,
          value: ref.value,
          onChanged: enabled && !isOptFixed ? onChanged : null,
        ));
  }

  return GestureDetector(
    child: Obx(
      () => Row(
        children: [
          Checkbox(
                  value: ref.value,
                  onChanged: enabled && !isOptFixed ? onChanged : null)
              .marginOnly(right: 5),
          Offstage(
            offstage: !ref.value || checkedIcon == null,
            child: checkedIcon?.marginOnly(right: 5),
          ),
          // Without `trailing`, keep the original Expanded(Text) layout.
          if (trailing == null)
            Expanded(
                child: Text(
              translate(label),
              style: TextStyle(color: disabledTextColor(context, enabled)),
            ))
          else ...[
            Flexible(
              child: Text(
                translate(label),
                style: TextStyle(color: disabledTextColor(context, enabled)),
              ),
            ),
            trailing,
            const Spacer(),
          ],
        ],
      ),
    ).marginOnly(left: _kOptionLeftMargin),
    onTap: enabled && !isOptFixed
        ? () {
            onChanged(!ref.value);
          }
        : null,
  );
}

// ignore: non_constant_identifier_names
Widget _Radio<T>(BuildContext context,
    {required T value,
    required T groupValue,
    required String label,
    required Function(T value)? onChanged,
    bool inline = false,
    bool autoNewLine = true}) {
  final onChange2 = onChanged != null
      ? (T? value) {
          if (value != null) {
            onChanged(value);
          }
        }
      : null;
  return GestureDetector(
    child: Row(
      mainAxisSize: inline ? MainAxisSize.min : MainAxisSize.max,
      children: [
        Radio<T>(value: value, groupValue: groupValue, onChanged: onChange2),
        Flexible(
          fit: inline ? FlexFit.loose : FlexFit.tight,
          child: Text(translate(label),
                  overflow: autoNewLine ? null : TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: _kContentFontSize,
                      color: disabledTextColor(context, onChange2 != null)))
              .marginOnly(left: 5),
        ),
      ],
    ).marginOnly(left: inline ? 0 : _kOptionLeftMargin),
    onTap: () => onChange2?.call(value),
  );
}

class WaylandCard extends StatefulWidget {
  const WaylandCard({Key? key}) : super(key: key);

  @override
  State<WaylandCard> createState() => _WaylandCardState();
}

class _WaylandCardState extends State<WaylandCard> {
  final restoreTokenKey = 'wayland-restore-token';
  static const _kClearShortcutsInhibitorEventKey =
      'clear-gnome-shortcuts-inhibitor-permission-res';
  final _clearShortcutsInhibitorFailedMsg = ''.obs;
  // Don't show the shortcuts permission reset button for now.
  // Users can change it manually:
  //   "Settings" -> "Apps" -> "capylink" -> "Permissions" -> "Inhibit Shortcuts".
  // For resetting(clearing) the permission from the portal permission store, you can
  // use (replace <desktop-id> with the capylink desktop file ID):
  //   busctl --user call org.freedesktop.impl.portal.PermissionStore \
  //   /org/freedesktop/impl/portal/PermissionStore org.freedesktop.impl.portal.PermissionStore \
  //   DeletePermission sss "gnome" "shortcuts-inhibitor" "<desktop-id>"
  // On a native install this is typically "capylink.desktop"; on Flatpak it is usually
  // the exported desktop ID derived from the Flatpak app-id (e.g. "com.capylink.capylink.desktop").
  //
  // We may add it back in the future if needed.
  final showResetInhibitorPermission = false;

  @override
  void initState() {
    super.initState();
    if (showResetInhibitorPermission) {
      platformFFI.registerEventHandler(
          _kClearShortcutsInhibitorEventKey, _kClearShortcutsInhibitorEventKey,
          (evt) async {
        if (!mounted) return;
        if (evt['success'] == true) {
          setState(() {});
        } else {
          _clearShortcutsInhibitorFailedMsg.value =
              evt['msg'] as String? ?? 'Unknown error';
        }
      });
    }
  }

  @override
  void dispose() {
    if (showResetInhibitorPermission) {
      platformFFI.unregisterEventHandler(
          _kClearShortcutsInhibitorEventKey, _kClearShortcutsInhibitorEventKey);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return futureBuilder(
      future: bind.mainHandleWaylandScreencastRestoreToken(
          key: restoreTokenKey, value: "get"),
      hasData: (restoreToken) {
        final hasShortcutsPermission = showResetInhibitorPermission &&
            bind.mainGetCommonSync(
                    key: "has-gnome-shortcuts-inhibitor-permission") ==
                "true";

        final children = [
          if (isLinux &&
              bind.mainIsInstalled() &&
              !bind.isOutgoingOnly() &&
              !bind.isDisableSettings() &&
              bind.mainGetCommonSync(key: 'is-drm-capture-supported') ==
                  'true') ...[
            _OptionCheckBox(
                context, 'Use DRM screen capture', kOptionAllowDrmCapture),
            Align(
              alignment: Alignment.topLeft,
              child: Text(translate('drm-capture-tip')),
            ).marginSymmetric(horizontal: capyOptionPadding.left),
          ],
          if (restoreToken.isNotEmpty)
            _buildClearScreenSelection(context, restoreToken),
          if (hasShortcutsPermission)
            _buildClearShortcutsInhibitorPermission(context),
        ];
        return Offstage(
          offstage: children.isEmpty,
          child: _Card(title: 'Wayland', children: children),
        );
      },
    );
  }

  Widget _buildClearScreenSelection(BuildContext context, String restoreToken) {
    onConfirm() async {
      final msg = await bind.mainHandleWaylandScreencastRestoreToken(
          key: restoreTokenKey, value: "clear");
      gFFI.dialogManager.dismissAll();
      if (msg.isNotEmpty) {
        msgBox(gFFI.sessionId, 'custom-nocancel', 'Error', msg, '',
            gFFI.dialogManager);
      } else {
        setState(() {});
      }
    }

    showConfirmMsgBox() => msgBoxCommon(
            gFFI.dialogManager,
            'Confirmation',
            Text(
              translate('confirm_clear_Wayland_screen_selection_tip'),
            ),
            [
              dialogButton('OK', onPressed: onConfirm),
              dialogButton('Cancel',
                  onPressed: () => gFFI.dialogManager.dismissAll())
            ]);

    return _Button(
      'Clear Wayland screen selection',
      showConfirmMsgBox,
      tip: 'clear_Wayland_screen_selection_tip',
      style: ButtonStyle(
        backgroundColor: MaterialStateProperty.all<Color>(
            Theme.of(context).colorScheme.error.withOpacity(0.75)),
      ),
    );
  }

  Widget _buildClearShortcutsInhibitorPermission(BuildContext context) {
    onConfirm() {
      _clearShortcutsInhibitorFailedMsg.value = '';
      bind.mainSetCommon(
          key: "clear-gnome-shortcuts-inhibitor-permission", value: "");
      gFFI.dialogManager.dismissAll();
    }

    showConfirmMsgBox() => msgBoxCommon(
            gFFI.dialogManager,
            'Confirmation',
            Text(
              translate('confirm-clear-shortcuts-inhibitor-permission-tip'),
            ),
            [
              dialogButton('OK', onPressed: onConfirm),
              dialogButton('Cancel',
                  onPressed: () => gFFI.dialogManager.dismissAll())
            ]);

    return Column(children: [
      Obx(
        () => _clearShortcutsInhibitorFailedMsg.value.isEmpty
            ? Offstage()
            : Align(
                alignment: Alignment.topLeft,
                child: Text(_clearShortcutsInhibitorFailedMsg.value,
                        style: DefaultTextStyle.of(context)
                            .style
                            .copyWith(color: Colors.red))
                    .marginOnly(bottom: 10.0)),
      ),
      _Button(
        'Reset keyboard shortcuts permission',
        showConfirmMsgBox,
        tip: 'clear-shortcuts-inhibitor-permission-tip',
        style: ButtonStyle(
          backgroundColor: MaterialStateProperty.all<Color>(
              Theme.of(context).colorScheme.error.withOpacity(0.75)),
        ),
      ),
    ]);
  }
}

// ignore: non_constant_identifier_names
Widget _Button(String label, Function() onPressed,
    {bool enabled = true, String? tip, ButtonStyle? style}) {
  var button = ElevatedButton(
    onPressed: enabled ? onPressed : null,
    child: Text(
      translate(label),
    ).marginSymmetric(horizontal: 15),
    style: style,
  );
  StatefulWidget child;
  if (tip == null) {
    child = button;
  } else {
    child = Tooltip(message: translate(tip), child: button);
  }
  return Row(children: [
    isDesktop ? Flexible(child: child) : child,
  ]).marginOnly(left: _kContentHMargin);
}

// ignore: non_constant_identifier_names
Widget _SubLabeledWidget(BuildContext context, String label, Widget child,
    {bool enabled = true}) {
  return Row(
    children: [
      Flexible(
        child: Text(
          '${translate(label)}: ',
          style: TextStyle(color: disabledTextColor(context, enabled)),
        ),
      ),
      SizedBox(
        width: 10,
      ),
      child,
    ],
  ).marginOnly(
    left: isDesktop ? capyOptionPadding.left : _kContentHMargin + 33,
    right: capyOptionPadding.right,
  );
}

Widget _lock(
  bool locked,
  String label,
  Function() onUnlock,
) {
  if (!locked) return const SizedBox.shrink();
  return Padding(
    padding: const EdgeInsets.only(top: 18),
    child: SizedBox(
      width: double.infinity,
      child: ElevatedButton.icon(
        style: ElevatedButton.styleFrom(
          minimumSize: const Size(0, 42),
          visualDensity: VisualDensity.standard,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        ),
        icon: const Icon(Icons.lock_open_outlined, size: 19),
        label: Text(translate(label),
            textAlign: TextAlign.center,
            style: const TextStyle(
                fontSize: 15,
                height: capyButtonLineHeight,
                fontWeight: FontWeight.w500)),
        onPressed: () async {
          final unlockPin = bind.mainGetUnlockPin();
          if (unlockPin.isEmpty || isUnlockPinDisabled()) {
            bool checked = await callMainCheckSuperUserPermission();
            if (checked) {
              onUnlock();
            }
          } else {
            checkUnlockPinDialog(unlockPin, onUnlock);
          }
        },
      ),
    ),
  );
}

_LabeledTextField(
    BuildContext context,
    String label,
    TextEditingController controller,
    String errorText,
    bool enabled,
    bool secure) {
  return Table(
    columnWidths: const {
      0: FixedColumnWidth(150),
      1: FlexColumnWidth(),
    },
    defaultVerticalAlignment: TableCellVerticalAlignment.middle,
    children: [
      TableRow(
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 10),
            child: Text(
              '${translate(label)}:',
              textAlign: TextAlign.right,
              style: TextStyle(
                fontSize: 16,
                color: disabledTextColor(context, enabled),
              ),
            ),
          ),
          TextField(
            controller: controller,
            enabled: enabled,
            obscureText: secure,
            autocorrect: false,
            decoration: InputDecoration(
              errorText: errorText.isNotEmpty ? errorText : null,
            ),
            style: TextStyle(
              color: disabledTextColor(context, enabled),
            ),
          ).workaroundFreezeLinuxMint(),
        ],
      ),
    ],
  ).marginOnly(bottom: 8);
}

class _CountDownButton extends StatefulWidget {
  _CountDownButton({
    Key? key,
    required this.text,
    required this.second,
    required this.onPressed,
  }) : super(key: key);
  final String text;
  final VoidCallback? onPressed;
  final int second;

  @override
  State<_CountDownButton> createState() => _CountDownButtonState();
}

class _CountDownButtonState extends State<_CountDownButton> {
  bool _isButtonDisabled = false;

  late int _countdownSeconds = widget.second;

  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _startCountdownTimer() {
    _timer = Timer.periodic(Duration(seconds: 1), (timer) {
      if (_countdownSeconds <= 0) {
        setState(() {
          _isButtonDisabled = false;
        });
        timer.cancel();
      } else {
        setState(() {
          _countdownSeconds--;
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return ElevatedButton(
      onPressed: _isButtonDisabled
          ? null
          : () {
              widget.onPressed?.call();
              setState(() {
                _isButtonDisabled = true;
                _countdownSeconds = widget.second;
              });
              _startCountdownTimer();
            },
      child: Text(
        _isButtonDisabled ? '$_countdownSeconds s' : translate(widget.text),
      ),
    );
  }
}

// Desktop opens the shortcut editor in the settings pane.
class _ShortcutsConfigureRow extends StatelessWidget {
  final VoidCallback? onTap;
  const _ShortcutsConfigureRow({this.onTap});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      mouseCursor: SystemMouseCursors.click,
      onTap: onTap ??
          () {
            Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => const DesktopKeyboardShortcutsPage(),
            ));
          },
      child: Row(
        children: [
          Expanded(
            child: Text(translate('Configure shortcuts...')),
          ),
          Icon(Icons.chevron_right_rounded,
              size: 20, color: Theme.of(context).hintColor),
        ],
      ).marginOnly(
        left: isDesktop ? capyOptionPadding.left : _kOptionLeftMargin,
        right: capyOptionPadding.right,
        top: 9,
        bottom: 9,
      ),
    );
  }
}

//#endregion

//#region dialogs

void changeSocks5Proxy() async {
  final socks = await bind.mainGetSocks();
  final proxyController =
      TextEditingController(text: socks.length == 3 ? socks[0] : '');
  final userController =
      TextEditingController(text: socks.length == 3 ? socks[1] : '');
  final pwdController =
      TextEditingController(text: socks.length == 3 ? socks[2] : '');
  // This option is only used by custom clients to lock the proxy settings.
  final fixed = isOptionFixed('proxy-url');
  var obscure = true;
  var busy = false;
  var open = true;
  String? error;

  await gFFI.dialogManager.show((setState, close, context) {
    Future<void> submit() async {
      if (fixed || busy) return;
      final proxy = proxyController.text.trim();
      final username = userController.text.trim();
      final password = pwdController.text.trim();
      setState(() {
        error = null;
        busy = true;
      });
      try {
        if (proxy.isNotEmpty) {
          final domainPort =
              proxy.contains('://') ? proxy.split('://')[1] : proxy;
          final message = await bind.mainTestIfValidServer(
              server: domainPort, testWithProxy: false);
          if (!open) return;
          if (message.isNotEmpty) {
            error = translate(message);
            return;
          }
        }
        await bind.mainSetSocks(
            proxy: proxy, username: username, password: password);
        if (open) close();
      } catch (_) {
        error = translate('Failed');
      } finally {
        if (open && error != null) setState(() => busy = false);
      }
    }

    final enabled = !fixed && !busy;
    return CustomAlertDialog(
      title: Text(translate('Socks5/Http(s) Proxy')),
      content: SizedBox(
        width: isDesktop ? 400 : 500,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (isDesktop) capyLinkFieldLabel(context, translate('Server')),
            TextField(
              controller: proxyController,
              autofocus: true,
              enabled: enabled,
              onChanged: (_) {
                if (error != null) setState(() => error = null);
              },
              decoration: InputDecoration(
                labelText: isDesktop ? null : translate('Server'),
                errorText: error,
                helperText: translate('default_proxy_tip'),
                helperMaxLines: 3,
              ),
            ).workaroundFreezeLinuxMint(),
            SizedBox(height: isDesktop ? 14 : 8),
            if (isDesktop) capyLinkFieldLabel(context, translate('Username')),
            TextField(
              controller: userController,
              enabled: enabled,
              decoration: InputDecoration(
                labelText: isDesktop ? null : translate('Username'),
              ),
            ).workaroundFreezeLinuxMint(),
            SizedBox(height: isDesktop ? 14 : 8),
            if (isDesktop) capyLinkFieldLabel(context, translate('Password')),
            TextField(
              controller: pwdController,
              enabled: enabled,
              obscureText: obscure,
              maxLength: bind.mainMaxEncryptLen(),
              decoration: InputDecoration(
                labelText: isDesktop ? null : translate('Password'),
                suffixIconConstraints:
                    isDesktop ? CapyLinkMenu.inputIconConstraints : null,
                suffixIcon: IconButton(
                  mouseCursor: WidgetStateMouseCursor.clickable,
                  iconSize: isDesktop ? 18 : null,
                  splashRadius: isDesktop ? 15 : null,
                  onPressed:
                      enabled ? () => setState(() => obscure = !obscure) : null,
                  icon: Icon(obscure ? Icons.visibility_off : Icons.visibility),
                ),
              ),
            ).workaroundFreezeLinuxMint(),
            if (busy) const LinearProgressIndicator().marginOnly(top: 8),
          ],
        ),
      ),
      actions: [
        dialogButton(fixed ? 'Close' : 'Cancel',
            onPressed: close, isOutline: true),
        if (!fixed) dialogButton('OK', onPressed: enabled ? submit : null),
      ],
      onSubmit: enabled ? submit : null,
      onCancel: close,
    );
  });
  open = false;
}

//#endregion
