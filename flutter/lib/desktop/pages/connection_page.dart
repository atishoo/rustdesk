// main window right pane

import 'package:flutter/material.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/model.dart' show ConnType;
import 'package:flutter_hbb/models/state_model.dart';
import 'package:get/get.dart';
import 'package:window_manager/window_manager.dart';
import 'package:flutter_hbb/models/peer_model.dart';

import '../../common.dart';
import '../../common/formatter/id_formatter.dart';
import '../../common/widgets/autocomplete.dart';
import '../../models/platform_model.dart';
import '../capylink_ui/connection_controls.dart';

/// Connection page for connecting to a remote peer.
class ConnectionPage extends StatefulWidget {
  const ConnectionPage({Key? key}) : super(key: key);

  @override
  State<ConnectionPage> createState() => _ConnectionPageState();
}

/// State for the connection page.
class _ConnectionPageState extends State<ConnectionPage>
    with SingleTickerProviderStateMixin, WindowListener {
  /// Controller for the id input bar.
  final _idController = IDTextEditingController();

  final RxBool _idInputFocused = false.obs;
  final FocusNode _idFocusNode = FocusNode();
  final TextEditingController _idEditingController = TextEditingController();

  bool isWindowMinimized = false;

  final AllPeersLoader _allPeersLoader = AllPeersLoader();

  // https://github.com/flutter/flutter/issues/157244
  List<Peer> _autocompleteOpts = [];

  @override
  void initState() {
    super.initState();
    _allPeersLoader.init((update) {
      setState(update);
      if (_idFocusNode.hasFocus && _autocompleteOpts.isNotEmpty) {
        _updateSuggestions(_idEditingController.value);
      }
    });
    _idFocusNode.addListener(onFocusChanged);
    if (_idController.text.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        final lastRemoteId = await bind.mainGetLastRemoteId();
        if (lastRemoteId != _idController.id) {
          setState(() {
            _idController.id = lastRemoteId;
          });
        }
      });
    }
    Get.put<TextEditingController>(_idEditingController);
    Get.put<IDTextEditingController>(_idController);
    windowManager.addListener(this);
  }

  @override
  void dispose() {
    _idController.dispose();
    windowManager.removeListener(this);
    _allPeersLoader.clear();
    _idFocusNode.removeListener(onFocusChanged);
    _idFocusNode.dispose();
    _idEditingController.dispose();
    if (Get.isRegistered<IDTextEditingController>()) {
      Get.delete<IDTextEditingController>();
    }
    if (Get.isRegistered<TextEditingController>()) {
      Get.delete<TextEditingController>();
    }
    super.dispose();
  }

  @override
  void onWindowEvent(String eventName) {
    super.onWindowEvent(eventName);
    if (eventName == 'minimize') {
      isWindowMinimized = true;
    } else if (eventName == 'maximize' || eventName == 'restore') {
      if (isWindowMinimized && isWindows) {
        // windows can't update when minimized.
        Get.forceAppUpdate();
      }
      isWindowMinimized = false;
    }
  }

  @override
  void onWindowEnterFullScreen() {
    // Remove edge border by setting the value to zero.
    stateGlobal.resizeEdgeSize.value = 0;
  }

  @override
  void onWindowLeaveFullScreen() {
    // Restore edge border to default edge size.
    stateGlobal.resizeEdgeSize.value = stateGlobal.isMaximized.isTrue
        ? kMaximizeEdgeSize
        : windowResizeEdgeSize;
  }

  @override
  void onWindowClose() {
    super.onWindowClose();
    bind.mainOnMainWindowClose();
  }

  void onFocusChanged() {
    _idInputFocused.value = _idFocusNode.hasFocus;
    if (_idFocusNode.hasFocus) {
      if (_allPeersLoader.needLoad) {
        _allPeersLoader.getAllPeers();
      }

      final textLength = _idEditingController.value.text.length;
      // Select all to facilitate removing text, just following the behavior of address input of chrome.
      _idEditingController.selection =
          TextSelection(baseOffset: 0, extentOffset: textLength);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ConnectionControls(
      field: _buildRemoteIDTextField(context),
      connect: onConnect,
    );
  }

  void onConnect(ConnType type, {bool requestApproval = false}) {
    connect(context, _idController.id,
        loginMethod: requestApproval ? 'request-approval' : '',
        isFileTransfer: type == ConnType.fileTransfer,
        isViewCamera: type == ConnType.viewCamera,
        isTerminal: type == ConnType.terminal,
        isTcpTunneling: type == ConnType.portForward);
  }

  String _searchText(String text) {
    final compact = trimID(text);
    return int.tryParse(compact) == null ? text : compact;
  }

  bool get _loadingPeers =>
      _allPeersLoader.peers.isEmpty && !_allPeersLoader.isPeersLoaded;

  List<Peer> _updateSuggestions(TextEditingValue value) {
    if (value.text.isEmpty) {
      _autocompleteOpts = const [];
    } else if (_loadingPeers) {
      _autocompleteOpts = [Peer.loading()];
    } else {
      final query = _searchText(value.text).toLowerCase();
      _autocompleteOpts = _allPeersLoader.peers
          .where((peer) =>
              peer.id.toLowerCase().contains(query) ||
              peer.username.toLowerCase().contains(query) ||
              peer.hostname.toLowerCase().contains(query) ||
              peer.displayAlias.toLowerCase().contains(query))
          .toList();
      _allPeersLoader.queryOnlines(_autocompleteOpts);
    }
    return _autocompleteOpts;
  }

  /// UI for the remote ID TextField.
  /// Search for a peer.
  Widget _buildRemoteIDTextField(BuildContext context) {
    return LayoutBuilder(
        builder: (context, constraints) => RawAutocomplete<Peer>(
              displayStringForOption: (peer) => formatID(peer.id),
              optionsBuilder: _updateSuggestions,
              focusNode: _idFocusNode,
              textEditingController: _idEditingController,
              fieldViewBuilder: (
                BuildContext context,
                TextEditingController fieldTextEditingController,
                FocusNode fieldFocusNode,
                VoidCallback onFieldSubmitted,
              ) {
                if (fieldTextEditingController.text != _idController.text) {
                  updateTextAndPreserveSelection(
                      fieldTextEditingController, _idController.text);
                }
                return Obx(() => TextField(
                      autocorrect: false,
                      enableSuggestions: false,
                      keyboardType: TextInputType.visiblePassword,
                      focusNode: fieldFocusNode,
                      style: const TextStyle(fontSize: 18),
                      maxLines: 1,
                      textAlignVertical: TextAlignVertical.center,
                      cursorColor: MyTheme.accent,
                      decoration: InputDecoration(
                        prefixIcon: constraints.maxWidth > 200
                            ? Icon(Icons.desktop_windows_outlined,
                                size: 21,
                                color: Theme.of(context).iconTheme.color)
                            : null,
                        constraints: BoxConstraints.tightFor(
                            height: constraints.maxHeight),
                        isDense: true,
                        filled: false,
                        counterText: '',
                        hintText: _idInputFocused.value
                            ? null
                            : translate('Enter Remote ID'),
                        hintStyle: TextStyle(
                            color: Theme.of(context)
                                .textTheme
                                .bodySmall
                                ?.color
                                ?.withAlpha(143)),
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 0),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide:
                              BorderSide(color: Theme.of(context).hintColor),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: const BorderSide(
                              color: MyTheme.accent, width: 1.5),
                        ),
                      ),
                      controller: fieldTextEditingController,
                      inputFormatters: [IDTextInputFormatter()],
                      onChanged: (v) {
                        _idController.id = v;
                      },
                      onSubmitted: (_) {
                        onConnect(ConnType.defaultConn);
                      },
                    ).workaroundFreezeLinuxMint());
              },
              onSelected: (option) {
                setState(() {
                  _idController.id = option.id;
                  FocusScope.of(context).unfocus();
                });
              },
              optionsViewBuilder: (context, onSelected, _) =>
                  ConnectionSuggestions(
                width: constraints.maxWidth,
                peers: _autocompleteOpts,
                query: _searchText(_idEditingController.text),
                loading: _loadingPeers,
                onSelected: onSelected,
              ),
            ));
  }
}
