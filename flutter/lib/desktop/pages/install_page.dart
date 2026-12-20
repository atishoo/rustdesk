import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/desktop/widgets/install_directory_confirmation.dart';
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:get/get.dart';
import 'package:path/path.dart';
import 'package:url_launcher/url_launcher_string.dart';
import 'package:window_manager/window_manager.dart';

import '../capylink_ui/detail_page.dart';
import '../capylink_ui/main_window.dart';
import '../capylink_ui/menu.dart';
import '../capylink_ui/session_tools.dart';
import '../capylink_ui/settings.dart';

class InstallPage extends StatefulWidget {
  const InstallPage({Key? key}) : super(key: key);

  @override
  State<InstallPage> createState() => _InstallPageState();
}

class _InstallPageState extends State<InstallPage> {
  final tabController = DesktopTabController(tabType: DesktopTabType.main);

  _InstallPageState() {
    Get.put<DesktopTabController>(tabController);
    const label = "install";
    tabController.add(TabInfo(
        key: label,
        label: label,
        closable: false,
        page: _InstallPageBody(
          key: const ValueKey(label),
        )));
  }

  @override
  void dispose() {
    super.dispose();
    Get.delete<DesktopTabController>();
  }

  @override
  Widget build(BuildContext context) {
    return DragToResizeArea(
      resizeEdgeSize: stateGlobal.resizeEdgeSize.value,
      enableResizeEdges: windowManagerEnableResizeEdges,
      child: Scaffold(
        body: DesktopTab(
          controller: tabController,
          windowBuilder: (actions, dragRegion) => Column(children: [
            if (!kUseCompatibleUiMode)
              LayoutBuilder(builder: (context, size) {
                return SizedBox(
                  height: 40,
                  child: Row(children: [
                    Expanded(
                      child: dragRegion(Align(
                        alignment: Alignment.centerLeft,
                        child: Container(
                          width: detailPaneWidth(size.maxWidth),
                          color: localPaneColor(context),
                        ),
                      )),
                    ),
                    actions,
                  ]),
                );
              }),
            Expanded(child: tabController.state.value.selectedTabInfo.page),
          ]),
        ),
      ),
    );
  }
}

class _InstallPageBody extends StatefulWidget {
  const _InstallPageBody({Key? key}) : super(key: key);

  @override
  State<_InstallPageBody> createState() => _InstallPageBodyState();
}

class _InstallPageBodyState extends State<_InstallPageBody>
    with WindowListener {
  static const _printerStatusTimeout = Duration(seconds: 5);

  late final TextEditingController controller;
  final RxBool startmenu = true.obs;
  final RxBool desktopicon = true.obs;
  final RxBool printer = false.obs;
  final RxBool showProgress = false.obs;
  final RxBool btnEnabled = true.obs;
  final RxBool cancelEnabled = true.obs;

  _InstallPageBodyState() {
    controller = TextEditingController(text: bind.installInstallPath());
    final installOptions = jsonDecode(bind.installInstallOptions());
    startmenu.value = installOptions['STARTMENUSHORTCUTS'] != '0';
    desktopicon.value = installOptions['DESKTOPSHORTCUTS'] != '0';
    printer.value = installOptions['PRINTER'] == '1';
  }

  Future<void> _loadPrinterStatus() async {
    btnEnabled.value = false;
    showProgress.value = true;
    try {
      final status = await bind
          .mainGetCommon(key: 'is-printer-installed')
          .timeout(_printerStatusTimeout);
      printer.value = status == 'true';
      if (status != 'true' && status != 'false') {
        debugPrint('Failed to check printer installation status: $status');
      }
    } catch (e) {
      printer.value = false;
      debugPrint('Failed to check printer installation status: $e');
    } finally {
      showProgress.value = false;
      btnEnabled.value = true;
    }
  }

  @override
  void initState() {
    windowManager.addListener(this);
    super.initState();
    if (printer.value) {
      _loadPrinterStatus();
    }
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    super.dispose();
  }

  @override
  void onWindowClose() {
    gFFI.close();
    super.onWindowClose();
    windowManager.setPreventClose(false);
    windowManager.close();
  }

  Widget _option(RxBool option, String label, IconData icon) {
    return Obx(() => CapyLinkSecurityOption(
          label: label,
          icon: icon,
          value: option.value,
          onChanged: btnEnabled.value ? (value) => option.value = value : null,
        ));
  }

  @override
  Widget build(BuildContext context) {
    final palette = CapyLinkMenu(context);
    final secondary = sessionToolButton(secondary: palette);
    final link = TextButton.styleFrom(
      foregroundColor: palette.accent,
      textStyle: palette.theme.textTheme.bodyMedium,
      shape: const RoundedRectangleBorder(borderRadius: capyButtonCorners),
    );
    const agreementUrl = 'https://rustdesk.com/privacy.html';
    return Theme(
      data: palette.inputTheme,
      child: CapyLinkDetailPage(
        title: translate(appName),
        navigation: [
          if (version.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Text('${translate('Version')} $version',
                  style: TextStyle(
                      color: palette.dark
                          ? Colors.white70
                          : const Color(0xff35516d))),
            ),
        ],
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              CapyLinkPageTitle(translate('Installation')),
              CapyLinkSettingsSection(
                title: translate('Installation Path'),
                children: [
                  Row(children: [
                    Expanded(
                      child: TextField(
                        controller: controller,
                        readOnly: true,
                        style: palette.theme.textTheme.bodyMedium,
                        decoration: const InputDecoration(
                          prefixIconConstraints:
                              CapyLinkMenu.inputIconConstraints,
                          prefixIcon: Icon(Icons.folder_outlined, size: 18),
                        ),
                      ).workaroundFreezeLinuxMint(),
                    ),
                    const SizedBox(width: 12),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 160),
                      child: Obx(() => FilledButton(
                            onPressed:
                                btnEnabled.value ? selectInstallPath : null,
                            style: secondary,
                            child: Text(translate('Change Path')),
                          )),
                    ),
                  ]),
                  ValueListenableBuilder<TextEditingValue>(
                    valueListenable: controller,
                    builder: (context, value, child) =>
                        InstallDirectoryWarning(directoryPath: value.text),
                  ),
                ],
              ),
              CapyLinkSettingsSection(title: '', children: [
                _option(startmenu, 'Create start menu shortcuts',
                    Icons.grid_view_rounded),
                _option(desktopicon, 'Create desktop icon',
                    Icons.desktop_windows_outlined),
                _option(printer, 'Install {$appName} Printer',
                    Icons.print_outlined),
              ]),
              const SizedBox(height: 16),
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(translate('agreement_tip'),
                      style: TextStyle(
                          color: palette.dark
                              ? Colors.white70
                              : const Color(0xff525866))),
                  Tooltip(
                    message: agreementUrl,
                    child: TextButton.icon(
                      onPressed: () => launchUrlString(agreementUrl),
                      style: link,
                      icon: const Icon(Icons.open_in_new_rounded, size: 16),
                      label: Text(translate('End-user license agreement')),
                    ),
                  ),
                ],
              ),
              SizedBox(
                height: 20,
                child: Center(
                  child: Obx(() => showProgress.value
                      ? LinearProgressIndicator(
                          color: palette.accent,
                          backgroundColor: palette.highlight)
                      : const SizedBox.shrink()),
                ),
              ),
              Row(children: [
                Expanded(
                  child: Obx(() => FilledButton(
                        style: secondary,
                        onPressed: cancelEnabled.value
                            ? () => windowManager.close()
                            : null,
                        child: Text(translate('Cancel')),
                      )),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Obx(() => FilledButton(
                        style: sessionToolButton(),
                        onPressed: btnEnabled.value ? install : null,
                        child: Text(translate('Accept and Install')),
                      )),
                ),
              ]),
              if (!bind.installShowRunWithoutInstall())
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Center(
                    child: Obx(() => TextButton.icon(
                          icon:
                              const Icon(Icons.screen_share_outlined, size: 18),
                          label: Text(translate('Run without install')),
                          onPressed: btnEnabled.value
                              ? () => bind.installRunWithoutInstall()
                              : null,
                          style: link,
                        )),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> install() async {
    if (!btnEnabled.value) return;
    final installPath = controller.text;
    do_install() {
      btnEnabled.value = false;
      cancelEnabled.value = false;
      showProgress.value = true;
      String args = '';
      if (startmenu.value) args += ' startmenu';
      if (desktopicon.value) args += ' desktopicon';
      if (printer.value) args += ' printer';
      bind.installInstallMe(options: args, path: installPath);
    }

    btnEnabled.value = false;
    try {
      final confirmed =
          await confirmInstallDirectory(this.context, targetPath: installPath);
      if (!mounted || !confirmed) return;
      do_install();
    } finally {
      if (mounted && !showProgress.value) btnEnabled.value = true;
    }
  }

  void selectInstallPath() async {
    String? install_path = await FilePicker.platform
        .getDirectoryPath(initialDirectory: controller.text);
    if (install_path != null) {
      controller.text = join(install_path, await bind.mainGetAppName());
    }
  }
}
