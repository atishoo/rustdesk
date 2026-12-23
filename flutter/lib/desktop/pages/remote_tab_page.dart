import 'dart:convert';
import 'dart:async';
import 'dart:ui' as ui;

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/shared_state.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_hbb/desktop/capylink_ui/session_tools.dart'
    show sessionConnectionIcon;
import 'package:flutter_hbb/desktop/pages/remote_page.dart';
import 'package:flutter_hbb/desktop/widgets/remote_toolbar.dart';
import 'package:flutter_hbb/desktop/widgets/remote_tab_drag.dart';
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/desktop/capylink_ui/main_window.dart'
    show capyButtonCorners;
import 'package:flutter_hbb/desktop/capylink_ui/menu.dart';
import 'package:flutter_hbb/desktop/widgets/popup_menu.dart';
import 'package:flutter_hbb/utils/multi_window_manager.dart';
import 'package:get/get.dart';
import 'package:bot_toast/bot_toast.dart';
import 'package:uuid/uuid.dart';

import '../../common/widgets/dialog.dart';
import '../../models/platform_model.dart';

class ConnectionTabPage extends StatefulWidget {
  final Map<String, dynamic> params;

  const ConnectionTabPage({Key? key, required this.params}) : super(key: key);

  @override
  State<ConnectionTabPage> createState() => _ConnectionTabPageState(params);
}

class _ConnectionTabPageState extends State<ConnectionTabPage> {
  final tabController =
      Get.put(DesktopTabController(tabType: DesktopTabType.remoteScreen));
  final contentKey = UniqueKey();
  static const IconData selectedIcon = Icons.desktop_windows_sharp;
  static const IconData unselectedIcon = Icons.desktop_windows_outlined;

  bool _isScreenRectSet = false;

  _ConnectionTabPageState(Map<String, dynamic> params) {
    RemoteCountState.init();
    final screenRect = parseParamScreenRect(params);
    _isScreenRectSet = screenRect != null;
    tryMoveToScreenAndSetFullscreen(screenRect);
    if (params['id'] != null) {
      tabController.onSelected = (key) {
        final page = tabController.widget(key) as RemotePage;
        bind.setCurSessionId(sessionId: page.sessionId!);
        WindowController.fromWindowId(params['windowId'])
            .setTitle(getWindowNameWithId(page.id));
        for (final tab in tabController.state.value.tabs) {
          if (tab.peerId == page.id) {
            UnreadChatCountState.find(tab.key).value = 0;
          }
        }
      };
      _addTab(params);
      _update_remote_count();
    }
    tabController.onRemoved = (_, key) => _onTabRemoved(key);
    tabController.onClear = () {
      _drag.cancel();
      _drag.hover(null);
      _moving.clear();
      for (final tab in tabController.state.value.tabs) {
        ConnectionTypeState.delete(tab.key);
      }
    };
    capyLinkWinManager.setMethodHandler(_remoteMethodHandler);
  }

  void _addTab(Map<String, dynamic> params, {int? at}) {
    final id = params['id'] as String;
    // Each independently opened display already owns a separate UI session.
    final sessionId = params['session_id'] == null
        ? const Uuid().v4obj()
        : SessionID(params['session_id']);
    final key = sessionId.toString();
    ConnectionTypeState.init(key);
    final tab = TabInfo(
      key: key,
      label: key,
      selectedIcon: selectedIcon,
      unselectedIcon: unselectedIcon,
      onTabCloseButton: () async {
        if (await desktopTryShowTabAuditDialogCloseCancelled(
          id: key,
          tabController: tabController,
        )) {
          return;
        }
        tabController.closeBy(key);
      },
      page: RemotePage(
        key: ValueKey(key),
        id: id,
        sessionId: sessionId,
        tabWindowId: params['tab_window_id'],
        display: params['display'],
        displays: params['displays']?.cast<int>(),
        password: params['password'],
        loginMethod: params['loginMethod'] ?? '',
        toolbarState: ToolbarState(),
        tabController: tabController,
        switchUuid: params['switch_uuid'],
        forceRelay: params['forceRelay'],
        isSharedPassword: params['isSharedPassword'],
        expectedRendezvous: params['expectedRendezvous'],
      ),
    );
    tabController.add(tab, at: at);
  }

  @override
  void initState() {
    super.initState();

    final drop = widget.params['drop'];
    if (drop != null) {
      _positionDetachedWindow(drop);
    } else if (!_isScreenRectSet) {
      Future.delayed(Duration.zero, () {
        restoreWindowPosition(
          WindowType.RemoteDesktop,
          windowId: windowId(),
          peerId: widget.params['id'],
          display: widget.params['display'],
        );
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scaffold = Scaffold(
      backgroundColor: Theme.of(context).colorScheme.background,
      body: DesktopTab(
        controller: tabController,
        onWindowCloseButton: handleWindowCloseButton,
        tail: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const AddButton(),
            _RelativeMouseModeHint(tabController: tabController),
          ],
        ),
        pageViewBuilder: (pageView) => pageView,
        labelGetter: (key) {
          final page = tabController.widget(key) as RemotePage;
          final label = DesktopTab.tablabelGetter(page.id);
          if (tabController.state.value.tabs
              .any((tab) => tab.key != key && tab.peerId == page.id)) {
            final display = CurrentDisplayState.find(key).value;
            final screen = display == kAllDisplayValue
                ? translate('All monitors')
                : '#${display + 1}';
            return '$screen · ${label.value}'.obs;
          }
          return label;
        },
        tabDragBuilder: _drag.buildTab,
        tabBuilder: (key, icon, label, themeConf) => Obx(() {
          final connectionType = ConnectionTypeState.find(key);
          if (!connectionType.isValid()) {
            return Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                icon,
                label,
              ],
            );
          } else {
            final tab = Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                sessionConnectionIcon(context, icon, themeConf.iconSize,
                    connectionType, FingerprintState.find(key).value),
                label,
                unreadMessageCountBuilder(UnreadChatCountState.find(key))
                    .marginOnly(left: 4),
              ],
            );

            return Listener(
              onPointerDown: (e) {
                if (e.kind != ui.PointerDeviceKind.mouse) {
                  return;
                }
                final remotePage = tabController.widget(key) as RemotePage;
                if (remotePage.ffi.ffiModel.pi.isSet.isTrue && e.buttons == 2) {
                  showRightMenu(
                    (CancelFunc cancelFunc) {
                      return _tabMenuBuilder(key, cancelFunc);
                    },
                    target: e.position,
                  );
                }
              },
              child: tab,
            );
          }
        }),
      ),
    );
    final child = RepaintBoundary(key: _drag.boundary, child: scaffold);
    final tabWidget = isLinux
        ? buildVirtualWindowFrame(context, child)
        : workaroundWindowBorder(
            context,
            Obx(() => Container(
                  decoration: BoxDecoration(
                    border: Border.all(
                        color: MyTheme.color(context).border!,
                        width: stateGlobal.windowBorderWidth.value),
                  ),
                  child: child,
                )));
    return isMacOS || kUseCompatibleUiMode
        ? tabWidget
        : Obx(() => SubWindowDragToResizeArea(
              key: contentKey,
              child: tabWidget,
              // Specially configured for a better resize area and remote control.
              childPadding: kDragToResizeAreaPadding,
              resizeEdgeSize: stateGlobal.resizeEdgeSize.value,
              enableResizeEdges: subWindowManagerEnableResizeEdges,
              windowId: stateGlobal.windowId,
            ));
  }

  final _moving = <String>{};
  late final _drag = RemoteTabDrag(
      tabController,
      windowId(),
      (tab, point, outside) =>
          _moveTab(tab.page as RemotePage, drop: point, outside: outside));

  @override
  void dispose() {
    _drag.cancel();
    super.dispose();
  }

  Future<void> _positionDetachedWindow(List drop) async {
    final point = Offset(drop[0], drop[1]);
    final wc = WindowController.fromWindowId(windowId());
    // GTK and AppKit position windows in logical pixels. Capture bounds may
    // be scaled, for example on a Retina display.
    final screens =
        isWindows ? await getScreenRectList() : await getWindowScreenRects();
    final primaryTop = isMacOS && screens.isNotEmpty ? screens.first.top : 0.0;
    final screen = screens
        .map((rect) => rect.translate(0, -primaryTop))
        .where((rect) => rect.contains(point))
        .firstOrNull;
    if (screen == null || !mounted) return;
    if (await wc.isMaximized()) await wc.unmaximize();
    final frame = await wc.getFrame();
    final size = Size(frame.width.clamp(0.0, screen.width),
        frame.height.clamp(0.0, screen.height));
    final left = (point.dx - 150 * _drag.scale)
        .clamp(screen.left, screen.right - size.width);
    final top = (point.dy - kDesktopRemoteTabBarHeight * _drag.scale / 2)
        .clamp(screen.top, screen.bottom - size.height);
    await wc.setFrame(Offset(left, top) & size);
  }

  Future<void> _moveTab(RemotePage page,
      {Offset? drop, bool outside = false}) async {
    final session = page.mountedSessionId;
    if (session == null ||
        !page.ffi.ffiModel.pi.isSet.value ||
        page.ffi.closed ||
        !_moving.add(page.tabKey)) {
      return;
    }
    try {
      Offset? screenPoint;
      if (drop != null) {
        final frame =
            await WindowController.fromWindowId(windowId()).getFrame();
        if (!mounted || page.mountedSessionId != session) return;
        screenPoint = _drag.origin(frame) + drop * _drag.scale;
      }
      final moved = await DesktopMultiWindow.invokeMethod(
          kMainWindowId, kWindowEventMoveTabToNewWindow, {
        'window_id': windowId(),
        'id': page.id,
        'session_id': session.toString(),
        'expectedRendezvous': page.expectedRendezvous,
        if (screenPoint != null) 'drop': [screenPoint.dx, screenPoint.dy],
        'outside': outside,
        'can_split': tabController.length > 1,
      });
      if (moved != true) _moving.remove(page.tabKey);
    } catch (_) {
      _moving.remove(page.tabKey);
      if (mounted) showToast(translate('Failed'));
    }
  }

  // Note: Some dup code to ../widgets/remote_toolbar
  Widget _tabMenuBuilder(String key, CancelFunc cancelFunc) {
    final List<MenuEntryBase<String>> menu = [];
    final remotePage = tabController.widget(key) as RemotePage;
    final ffi = remotePage.ffi;
    final pi = ffi.ffiModel.pi;
    final perms = ffi.ffiModel.permissions;
    final sessionId = ffi.sessionId;
    final toolbarState = remotePage.toolbarState;
    menu.addAll([
      MenuEntryButton<String>(
        childBuilder: (_) => capyMenuLabel(
          toolbarState.hide.isTrue
              ? Icons.visibility_outlined
              : Icons.visibility_off_outlined,
          translate(toolbarState.hide.isTrue ? 'Show Toolbar' : 'Hide Toolbar'),
        ),
        proc: () {
          toolbarState.switchHide(sessionId);
          cancelFunc();
        },
      ),
    ]);

    if (tabController.state.value.tabs.length > 1) {
      final splitAction = MenuEntryButton<String>(
        childBuilder: (_) => capyMenuLabel(
            Icons.open_in_new_rounded, translate('Move tab to new window')),
        proc: () async {
          await _moveTab(remotePage);
          cancelFunc();
        },
      );
      menu.insert(1, splitAction);
    }

    if (perms['restart'] != false &&
        (pi.platform == kPeerPlatformLinux ||
            pi.platform == kPeerPlatformWindows ||
            pi.platform == kPeerPlatformMacOS)) {
      menu.add(MenuEntryButton<String>(
        childBuilder: (_) => capyMenuLabel(
            Icons.restart_alt_rounded, translate('Restart remote device')),
        proc: () {
          cancelFunc();
          showRestartRemoteDevice(
              pi, remotePage.id, sessionId, ffi.dialogManager);
        },
      ));
    }

    if (perms['keyboard'] != false && !ffi.ffiModel.viewOnly) {
      menu.add(
          RemoteMenuEntry.insertLock(sessionId, null, dismissFunc: cancelFunc));

      if (pi.platform == kPeerPlatformLinux || pi.sasEnabled) {
        menu.add(RemoteMenuEntry.insertCtrlAltDel(sessionId, null,
            dismissFunc: cancelFunc));
      }
    }

    menu.addAll([
      MenuEntryDivider<String>(),
      MenuEntryButton<String>(
        childBuilder: (_) => capyMenuLabel(
            Icons.fingerprint_rounded, translate('Copy Fingerprint')),
        proc: () {
          cancelFunc();
          onCopyFingerprint(FingerprintState.find(key).value);
        },
      ),
      MenuEntryButton<String>(
        childBuilder: (_) => capyMenuLabel(
            Icons.close_rounded, translate('Close'),
            danger: true),
        proc: () async {
          if (await desktopTryShowTabAuditDialogCloseCancelled(
            id: key,
            tabController: tabController,
          )) {
            return;
          }
          tabController.closeBy(key);
          cancelFunc();
        },
      )
    ]);

    return CapyLinkMenu(context, width: 252).attached(menu);
  }

  void _onTabRemoved(String key) {
    _moving.remove(key);
    _drag.cancelIfDragging(key);
    if (tabController.state.value.tabs.isEmpty) {
      // Keep calling until the window status is hidden.
      //
      // Workaround for Windows:
      // If you click other buttons and close in msgbox within a very short period of time, the close may fail.
      // `await WindowController.fromWindowId(windowId()).close();`.
      Future<void> loopCloseWindow() async {
        int c = 0;
        final windowController = WindowController.fromWindowId(windowId());
        while (c < 20 &&
            tabController.state.value.tabs.isEmpty &&
            (!await windowController.isHidden())) {
          await windowController.close();
          await Future.delayed(Duration(milliseconds: 100));
          c++;
        }
      }

      loopCloseWindow();
    }
    ConnectionTypeState.delete(key);
    stateGlobal.relativeMouseModeState.remove(key);
    _update_remote_count();
  }

  int windowId() {
    return widget.params["windowId"];
  }

  Future<bool> handleWindowCloseButton() async {
    final connLength = tabController.length;
    if (connLength == 1) {
      if (await desktopTryShowTabAuditDialogCloseCancelled(
        id: tabController.state.value.tabs[0].key,
        tabController: tabController,
      )) {
        return false;
      }
    }
    if (connLength <= 1) {
      tabController.clear();
      return true;
    } else {
      final bool res;
      if (!option2bool(kOptionEnableConfirmClosingTabs,
          bind.mainGetLocalOption(key: kOptionEnableConfirmClosingTabs))) {
        res = true;
      } else {
        res = await closeConfirmDialog();
      }
      if (res) {
        tabController.clear();
      }
      return res;
    }
  }

  _update_remote_count() =>
      RemoteCountState.find().value = tabController.length;

  Future<dynamic> _remoteMethodHandler(call, fromWindowId) async {
    if (call.method == kWindowEventTabPreview) {
      _drag.hover(call.arguments);
      return null;
    }
    dynamic returnValue;
    if (call.method == kWindowEventNewRemoteDesktop ||
        call.method == kWindowEventDropRemoteTab) {
      final args = jsonDecode(call.arguments);
      final id = args['id'];
      final drop = args['drop'];
      int? slot;
      if (call.method == kWindowEventDropRemoteTab) {
        final wc = WindowController.fromWindowId(windowId());
        if (await wc.isHidden() || await wc.isMinimized()) return null;
        final frame = await wc.getFrame();
        final point = Offset(drop[0], drop[1]);
        if (!mounted || !frame.contains(point)) return null;
        slot = _drag.slotAt((point - _drag.origin(frame)) / _drag.scale);
        if (slot == null) return null;
        _drag.hover(null);
      }
      final existing = tabController.state.value.tabs
          .firstWhereOrNull((tab) => tab.peerId == id);
      final sessionId = args['session_id'];
      if (existing != null && sessionId == null) {
        await windowOnTop(windowId());
        if (args['expectedRendezvous'] != null ||
            (existing.page as RemotePage).hasFixedRendezvous) {
          showToast(translate('Already exists'));
          return false;
        }
        return tabController.jumpToByKey(existing.key);
      }
      if (sessionId != null && tabController.widget(sessionId) != null) {
        await windowOnTop(windowId());
        showToast(translate('Already exists'));
        return false;
      }
      final screenRect = parseParamScreenRect(args);
      final prePeerCount = tabController.length;
      Future.delayed(Duration.zero, () async {
        if (stateGlobal.fullscreen.isTrue) {
          await WindowController.fromWindowId(windowId()).setFullscreen(false);
          stateGlobal.setFullscreen(false, procWnd: false);
        }
        if (drop != null && slot == null) {
          await _positionDetachedWindow(drop);
        } else {
          await setNewConnectWindowFrame(windowId(), id!, prePeerCount,
              WindowType.RemoteDesktop, args['display'], screenRect);
        }
        Future.delayed(Duration(milliseconds: isWindows ? 100 : 0), () async {
          await windowOnTop(windowId());
          // A reused, previously hidden macOS window can miss its first
          // vsync. Mount the transferred page so it can receive the stream.
          if (isMacOS && prePeerCount == 0 && args['session_id'] != null) {
            WidgetsBinding.instance.scheduleWarmUpFrame();
          }
        });
      });
      _addTab(args, at: slot);
      returnValue = true;
    } else if (call.method == kWindowDisableGrabKeyboard) {
      // ???
    } else if (call.method == "onDestroy") {
      tabController.clear();
    } else if (call.method == kWindowActionRebuild) {
      reloadCurrentWindow();
    } else if (call.method == kWindowEventActiveSession ||
        call.method == kWindowEventActiveRecentSession) {
      final target = call.arguments;
      final bool jumpOk;
      if (call.method == kWindowEventActiveRecentSession && target is Map) {
        final id = target['id'];
        final route = target['expectedRendezvous'];
        if (id is! String || route is! String) return false;
        final request = jsonEncode([id, route]);
        jumpOk = tabController.jumpTo(tabController.state.value.tabs.indexWhere((tab) {
          final page = tab.page;
          final sessionId = page is RemotePage ? page.mountedSessionId : null;
          return sessionId != null &&
              bind.sessionGetCommonSync(
                      sessionId: sessionId,
                      key: 'matches_recent_route',
                      param: request) ==
                  'true';
        }));
      } else if (call.method == kWindowEventActiveSession && target is Map) {
        final route = target['expectedRendezvous'];
        if (route is! String) return false;
        final request = jsonEncode([route, target['forceRelay'] == true]);
        jumpOk = tabController.jumpTo(tabController.state.value.tabs.indexWhere((tab) {
          final page = tab.page;
          if (page is! RemotePage) return false;
          final sessionId = page.mountedSessionId;
          return sessionId != null &&
              page.id == target['id'] &&
              bind.sessionGetCommonSync(
                      sessionId: sessionId,
                      key: 'fixed_route_ready',
                      param: request) ==
                  'true';
        }));
      } else if (call.method == kWindowEventActiveSession && target is String) {
        jumpOk = tabController.jumpTo(tabController.state.value.tabs.indexWhere((tab) {
          final page = tab.page;
          return page is RemotePage &&
              page.id == target &&
              !page.hasFixedRendezvous;
        }));
      } else {
        return false;
      }
      if (jumpOk) {
        windowOnTop(windowId());
      }
      return jumpOk;
    } else if (call.method == kWindowEventActiveDisplaySession) {
      final args = jsonDecode(call.arguments);
      final id = args['id'];
      final display = args['display'];
      final jumpOk = tabController.jumpToByKeyAndDisplay(id, display);
      if (jumpOk) {
        windowOnTop(windowId());
      }
      return jumpOk;
    } else if (call.method == kWindowEventGetRemoteList) {
      return tabController.state.value.tabs
          .map((e) => e.peerId)
          .toSet()
          .join(',');
    } else if (call.method == kWindowEventGetSessionIdList) {
      return tabController.state.value.tabs
          .map((e) => '${e.peerId},${e.key}')
          .join(';');
    } else if (call.method == kWindowEventGetCachedSessionData) {
      // Ready to show new window and close old tab.
      final args = jsonDecode(call.arguments);
      final id = args['id'];
      final close = args['close'];
      // A transfer retains its session ID. A new monitor has its own ID
      // and only needs the initiating device's cached peer information.
      final source = close
          ? tabController.widget(args['session_id'])
          : tabController.state.value.tabs.firstWhereOrNull((tab) {
              final page = tab.page as RemotePage;
              return page.id == id && page.mountedSessionId != null;
            })?.page;
      if (source is! RemotePage ||
          source.id != id ||
          source.mountedSessionId == null) {
        return null;
      }
      final model = source.ffi.ffiModel;
      if (close) {
        model.cachedPeerData.peerInfo['tab_display'] = model.pi.currentDisplay;
      }
      returnValue = model.cachedPeerData.toString();
      if (close) {
        source.prepareForTabTransfer();
        closeSessionOnDispose[source.tabKey] = false;
        tabController.closeBy(source.tabKey);
      }
    } else if (call.method == kWindowEventRemoteWindowCoords) {
      final remotePage =
          tabController.state.value.selectedTabInfo.page as RemotePage;
      final ffi = remotePage.ffi;
      final displayRect = ffi.ffiModel.displaysRect();
      if (displayRect != null) {
        final wc = WindowController.fromWindowId(windowId());
        Rect? frame;
        try {
          frame = await wc.getFrame();
        } catch (e) {
          debugPrint(
              "Failed to get frame of window $windowId, it may be hidden");
        }
        if (frame != null) {
          ffi.cursorModel.moveLocal(0, 0);
          final coords = RemoteWindowCoords(
              frame,
              CanvasCoords.fromCanvasModel(ffi.canvasModel),
              CursorCoords.fromCursorModel(ffi.cursorModel),
              displayRect);
          returnValue = jsonEncode(coords.toJson());
        }
      }
    } else if (call.method == kWindowEventSetFullscreen) {
      stateGlobal.setFullscreen(call.arguments == 'true');
    }
    _update_remote_count();
    return returnValue;
  }
}

/// A widget that displays a hint in the tab bar when relative mouse mode is active.
/// This helps users remember how to exit relative mouse mode.
class _RelativeMouseModeHint extends StatelessWidget {
  final DesktopTabController tabController;

  const _RelativeMouseModeHint({Key? key, required this.tabController})
      : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      // Check if there are any tabs
      if (tabController.state.value.tabs.isEmpty) {
        return const SizedBox.shrink();
      }

      // Get current selected tab's RemotePage
      final selectedTabInfo = tabController.state.value.selectedTabInfo;
      if (selectedTabInfo.page is! RemotePage) {
        return const SizedBox.shrink();
      }

      // Use global state to check relative mouse mode (synced from InputModel).
      // This avoids timing issues with FFI registration.
      final isRelativeMouseMode =
          stateGlobal.relativeMouseModeState[selectedTabInfo.key] ?? false;

      if (!isRelativeMouseMode) {
        return const SizedBox.shrink();
      }

      final dark = Theme.of(context).brightness == Brightness.dark;
      final color = dark ? const Color(0xffffb95c) : const Color(0xffad5b00);
      final shortcut = isMacOS ? 'Cmd+G' : 'Ctrl+Alt';
      // Longer translations need room beside the new connection button.
      final compact = MediaQuery.sizeOf(context).width < 900;
      final hint = translate('rel-mouse-exit-{$shortcut}-tip');
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        margin: const EdgeInsetsDirectional.only(start: 8),
        decoration: BoxDecoration(
          color: const Color(0xffed7b2f).withAlpha(dark ? 40 : 24),
          borderRadius: capyButtonCorners,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.mouse_outlined, size: 16, color: color),
            const SizedBox(width: 4),
            Text(
              compact ? shortcut : hint,
              semanticsLabel: hint,
              style: TextStyle(fontSize: 12, height: 1.5, color: color),
            ),
          ],
        ),
      );
    });
  }
}
