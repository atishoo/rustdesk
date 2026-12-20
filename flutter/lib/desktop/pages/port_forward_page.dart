import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:get/get.dart';

import '../capylink_ui/menu.dart';
import '../capylink_ui/peer_dialog.dart';
import '../capylink_ui/session_tools.dart';
import '../capylink_ui/tunnel.dart';

class PortForwardPage extends StatefulWidget {
  PortForwardPage({
    Key? key,
    required this.id,
    required this.password,
    this.loginMethod = '',
    required this.tabController,
    required this.isRDP,
    required this.isSharedPassword,
    this.forceRelay,
    this.connToken,
  }) : super(key: key);
  final String id;
  final String? password;
  final String loginMethod;
  final DesktopTabController tabController;
  final bool isRDP;
  final bool? forceRelay;
  final bool? isSharedPassword;
  final String? connToken;
  final SimpleWrapper<State<PortForwardPage>?> _lastState = SimpleWrapper(null);

  FFI get ffi => (_lastState.value! as _PortForwardPageState)._ffi;

  @override
  State<PortForwardPage> createState() {
    final state = _PortForwardPageState();
    _lastState.value = state;
    return state;
  }
}

class _PortForwardPageState extends State<PortForwardPage>
    with AutomaticKeepAliveClientMixin {
  late FFI _ffi;
  String get _tabKey => portForwardTabKey(widget.id, widget.isRDP);

  @override
  void initState() {
    super.initState();
    _ffi = FFI(null);
    _ffi.start(widget.id,
        isPortForward: true,
        password: widget.password,
        loginMethod: widget.loginMethod,
        isSharedPassword: widget.isSharedPassword,
        forceRelay: widget.forceRelay,
        connToken: widget.connToken,
        isRdp: widget.isRDP);
    Get.put<FFI>(_ffi, tag: _tabKey);
    // Call onSelected in post frame callback, since we cannot guarantee that the callback will not call setState.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          widget.tabController.length > 0 &&
          widget.tabController.state.value.selectedTabInfo.key == _tabKey) {
        widget.tabController.onSelected?.call(_tabKey);
      }
    });
  }

  @override
  void dispose() {
    _ffi.close();
    _ffi.dialogManager.dismissAll();
    Get.delete<FFI>(tag: _tabKey);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (!widget.isRDP) return TunnelMappings(ffi: _ffi);
    final palette = CapyLinkMenu(context);
    return Scaffold(
      backgroundColor: palette.dark ? const Color(0xff18191e) : Colors.white,
      body: Theme(
        data: palette.inputTheme,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 980),
            child: ListView(
              padding: const EdgeInsets.all(28),
              children: [
                rdpHeader(palette, widget.id),
                const SizedBox(height: 24),
                Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    border: Border.all(color: palette.border),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Column(children: [
                    rdpRow(
                      heading: true,
                      local:
                          capyLinkFieldLabel(context, translate('Local Port')),
                      host:
                          capyLinkFieldLabel(context, translate('Remote Host')),
                      remote:
                          capyLinkFieldLabel(context, translate('Remote Port')),
                    ),
                    buildRdp(),
                  ]),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget buildRdp() {
    return rdpRow(
      local: Align(
        alignment: AlignmentDirectional.centerStart,
        child: FilledButton.icon(
          style: sessionToolButton(),
          icon: const Icon(Icons.add_rounded, size: 18),
          onPressed: () => bind.sessionNewRdp(sessionId: _ffi.sessionId),
          label: Text(translate('New RDP')),
        ),
      ),
      host: const Text('localhost'),
      remote: const Text('RDP'),
    );
  }

  @override
  bool get wantKeepAlive => true;
}
