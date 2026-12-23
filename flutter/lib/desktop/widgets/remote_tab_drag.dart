import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/gestures.dart' show kTouchSlop;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../consts.dart';
import '../../models/state_model.dart';
import '../capylink_ui/main_window.dart' show capyButtonCorners;
import 'tabbar_widget.dart';

/// Drag visuals never own a session. Only the release can move a tab.
class RemoteTabDrag {
  static const _duration = Duration(milliseconds: 150);

  final DesktopTabController controller;
  final int windowId;
  final Future<void> Function(TabInfo, Offset, bool) onDetach;
  final boundary = GlobalKey();
  final _move = Rxn<({int from, int to, double dx, double shift})>();
  final _gap = Rxn<({int slot, String label, double width})>();

  RemoteTabDrag(this.controller, this.windowId, this.onDetach);

  BuildContext get _context => boundary.currentContext!;
  double get scale => isWindows ? View.of(_context).devicePixelRatio : 1;

  // Windows reports physical window bounds including resize borders.
  Offset origin(Rect frame) {
    if (!isWindows) return frame.topLeft;
    final size = View.of(_context).physicalSize;
    return frame.topLeft +
        Offset(
            (frame.width - size.width) / 2,
            stateGlobal.isMaximized.value
                ? (frame.height - size.height) / 2
                : 0);
  }

  Rect? _tabRect(TabInfo tab) {
    final box = tab.anchor.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.attached || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  // Use the actual scrolled tab positions, including variable-width titles.
  int? slotAt(Offset point, [TabInfo? dragged]) {
    if (boundary.currentContext == null || !stateGlobal.showTabBar.value) {
      return null;
    }
    final rtl = Directionality.of(_context) == TextDirection.rtl;
    final tabs = controller.state.value.tabs;
    final from = dragged == null ? -1 : tabs.indexOf(dragged);
    int? slot;
    for (var i = 0; i < tabs.length; i++) {
      final rect = _tabRect(tabs[i]);
      if (rect == null) continue;
      if (point.dy < rect.top || point.dy >= rect.bottom) return null;
      final dx = (point.dx - rect.center.dx) * (rtl ? -1 : 1);
      slot = i;
      if (dx < 0 || (dx == 0 && i < from)) break;
      slot = i + 1;
    }
    // Local moves remove the source before inserting at the destination.
    if (slot != null && from >= 0 && slot > from) slot--;
    return slot;
  }

  // Keep the anchors fixed for hit testing while the tabs slide into place.
  void _previewMove(int? to) {
    final tabs = controller.state.value.tabs;
    final from = tabs.indexOf(_dragged!);
    if (to == null || from < 0) {
      _move.value = null;
      return;
    }
    final source = _tabRect(tabs[from]);
    final target = _tabRect(tabs[to]);
    if (source == null || target == null) return;
    final right = target.center.dx > source.center.dx;
    _move.value = (
      from: from,
      to: to,
      dx: right ? target.right - source.right : target.left - source.left,
      shift: right ? -source.width : source.width,
    );
  }

  void hover(List? data) {
    if (boundary.currentContext == null || data == null) {
      _gap.value = null;
      return;
    }
    final frame = Rect.fromLTWH(0, 0, data[2], data[3]);
    final slot = slotAt((Offset(data[0], data[1]) - origin(frame)) / scale);
    _gap.value = slot == null
        ? null
        : (slot: slot, label: data[4] as String, width: data[5] as double);
  }

  Widget _placeholder(int slot) => Obx(() {
        final gap = _gap.value;
        return AnimatedSize(
          key: ValueKey(slot),
          duration: _duration,
          curve: Curves.easeOutCubic,
          alignment: AlignmentDirectional.centerStart,
          child: gap == null || gap.slot != slot
              ? const SizedBox.shrink()
              : _ghostTab(gap.label, gap.width),
        );
      });

  Widget _blurTab(Widget child, {bool enabled = true, double fade = 1}) =>
      Opacity(
        opacity: enabled ? .6 * fade : 1,
        child: ImageFiltered(
          enabled: enabled,
          imageFilter: ui.ImageFilter.blur(sigmaX: .65, sigmaY: .65),
          child: child,
        ),
      );

  Widget _ghostTab(String label, double width) => SizedBox(
        width: width,
        child: _blurTab(Container(
          height: kDesktopRemoteTabBarHeight - 12,
          margin: const EdgeInsets.symmetric(horizontal: 2),
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: MyTheme.accent.withAlpha(38),
            borderRadius: capyButtonCorners,
          ),
          child: Row(children: [
            Icon(Icons.desktop_windows_outlined,
                size: 18, color: MyTheme.accent),
            const SizedBox(width: 5),
            Flexible(
                child: Text(label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: MyTheme.accent))),
          ]),
        )),
      );

  TabInfo? _dragged;
  late String _label;
  late double _width;
  late Offset _point;
  late Offset _origin;
  final _targets = <int, Rect>{};
  int? _hovered;
  ui.Image? _image;
  OverlayEntry? _localPreview;
  bool _native = false;
  bool _scheduled = false;

  Widget buildTab(TabInfo tab, String label, Widget child) {
    final index = controller.state.value.tabs.indexOf(tab);
    return Row(
        key: ValueKey(tab.key),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(child: _placeholder(index)),
          Listener(
            key: tab.anchor,
            onPointerCancel: (_) => cancel(),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanStart: (details) {
                if (details.kind != ui.PointerDeviceKind.trackpad) {
                  _start(tab, label, details.globalPosition);
                }
              },
              onPanUpdate: (details) => _update(details.globalPosition),
              onPanCancel: cancel,
              onPanEnd: (details) => _finish(details.globalPosition),
              child: Obx(() {
                final move = _move.value;
                final dragging = move?.from == index;
                var dx = 0.0;
                if (move != null &&
                    index >= math.min(move.from, move.to) &&
                    index <= math.max(move.from, move.to)) {
                  dx = dragging ? move.dx : move.shift;
                }
                return TweenAnimationBuilder<double>(
                  duration: move == null ? Duration.zero : _duration,
                  curve: Curves.easeOutCubic,
                  tween: Tween(end: dx),
                  builder: (_, x, child) {
                    // Fade in at the destination as the neighboring tabs clear it.
                    final fade = dragging
                        ? (1 - (dx - x).abs() / (_width * .25)).clamp(0.0, 1.0)
                        : 1.0;
                    return Transform.translate(
                      offset: Offset(dragging ? dx : x, 0),
                      child: _blurTab(child!, enabled: dragging, fade: fade),
                    );
                  },
                  child: IgnorePointer(ignoring: move != null, child: child),
                );
              }),
            ),
          ),
          if (index == controller.length - 1)
            Center(child: _placeholder(index + 1)),
        ]);
  }

  bool _onKey(KeyEvent event) {
    if (event.logicalKey != LogicalKeyboardKey.escape) return false;
    cancel();
    return true;
  }

  Future<void> _start(TabInfo tab, String label, Offset point) async {
    if (_dragged != null) return;
    _dragged = tab;
    _label = label;
    _width = tab.anchor.currentContext!.size!.width;
    _point = point;
    HardwareKeyboard.instance.addHandler(_onKey);
    final state = controller.state.value;
    if (state.selectedTabInfo != tab) {
      controller.jumpTo(state.tabs.indexOf(tab));
    }
    // A failed GPU readback must not prevent the tab itself being moved.
    try {
      await _showPreview(tab);
    } on Exception {
      if (_dragged == tab) _update(_point);
    }
  }

  Future<void> _showPreview(TabInfo tab) async {
    await WidgetsBinding.instance.endOfFrame;
    if (_dragged != tab) return;
    final box =
        boundary.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final density = scale;
    final ratio =
        math.min(.82, math.min(640 / box.size.width, 420 / box.size.height)) *
            density;
    final snapshot = await box.toImage(pixelRatio: ratio);
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final rect = Rect.fromLTWH(
        0, 0, snapshot.width.toDouble(), snapshot.height.toDouble());
    canvas.clipRRect(
        RRect.fromRectAndRadius(rect, Radius.circular(10 * density)));
    canvas.drawImage(
        snapshot,
        Offset.zero,
        Paint()
          ..imageFilter = ui.ImageFilter.blur(
              sigmaX: 2.5 * density,
              sigmaY: 2.5 * density,
              tileMode: TileMode.clamp));
    final picture = recorder.endRecording();
    final ui.Image image;
    try {
      image = await picture.toImage(snapshot.width, snapshot.height);
    } finally {
      snapshot.dispose();
      picture.dispose();
    }
    if (_dragged != tab) {
      image.dispose();
      return;
    }
    _image = image;
    // Wayland compositors own global window positions. Keep the visual local.
    if (isLinux && !isLinuxGdkX11()) {
      _localPreview = OverlayEntry(
          builder: (_) => Positioned(
              left: _point.dx - image.width / 3,
              top: _point.dy + 16,
              child: IgnorePointer(
                  child:
                      Opacity(opacity: .68, child: RawImage(image: image)))));
      Overlay.of(_context).insert(_localPreview!);
      return;
    }
    final bytes = await image.toByteData();
    final frame = await WindowController.fromWindowId(windowId).getFrame();
    if (_image != image || bytes == null) return;
    _origin = origin(frame);
    _native = true;
    final targets = await DesktopMultiWindow.invokeMethod(
        kMainWindowId, kWindowEventTabPreview, [
      ..._previewPosition(),
      image.width,
      image.height,
      bytes.buffer.asUint8List()
    ]);
    if (_image != image) return;
    for (final t in targets) {
      _targets[t[0]] = Rect.fromLTWH(t[1], t[2], t[3], t[4]);
    }
    _update(_point);
  }

  List<int> _previewPosition() {
    final p = _origin + _point * scale;
    return [(p.dx - _image!.width / 3).round(), (p.dy + 16 * scale).round()];
  }

  void _update(Offset point) {
    if (_dragged == null) return;
    _point = point;
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.scheduleFrameCallback((_) {
      _scheduled = false;
      if (_dragged == null) return;
      final inside =
          (Offset.zero & MediaQuery.sizeOf(_context)).contains(_point);
      final slot = inside ? slotAt(_point, _dragged) : null;
      _previewMove(slot);
      _localPreview?.markNeedsBuild();
      if (!_native) return;
      DesktopMultiWindow.invokeMethod(
          kMainWindowId, kWindowEventTabPreview, _previewPosition());
      final screen = _origin + _point * scale;
      int? next;
      if (!inside) {
        for (final target in _targets.entries) {
          if (target.value.contains(screen)) {
            next = target.key;
            break;
          }
        }
      }
      if (_hovered != null && _hovered != next) {
        DesktopMultiWindow.invokeMethod(
            _hovered!, kWindowEventTabPreview, null);
      }
      _hovered = next;
      if (next != null) {
        final frame = _targets[next]!;
        final local = screen - frame.topLeft;
        DesktopMultiWindow.invokeMethod(next, kWindowEventTabPreview,
            [local.dx, local.dy, frame.width, frame.height, _label, _width]);
      }
    });
  }

  void cancelIfDragging(String id) {
    if (_dragged?.key == id) cancel();
  }

  void cancel() {
    if (_dragged == null) return;
    _dragged = null;
    HardwareKeyboard.instance.removeHandler(_onKey);
    _move.value = null;
    if (_hovered != null) {
      DesktopMultiWindow.invokeMethod(_hovered!, kWindowEventTabPreview, null);
      _hovered = null;
    }
    if (_native) {
      DesktopMultiWindow.invokeMethod(
          kMainWindowId, kWindowEventTabPreview, []);
      _native = false;
    }
    _targets.clear();
    _localPreview?.remove();
    _localPreview?.dispose();
    _localPreview = null;
    _image?.dispose();
    _image = null;
  }

  Future<void> _finish(Offset point) async {
    final tab = _dragged;
    if (tab == null) return;
    final inside = (Offset.zero & MediaQuery.sizeOf(_context)).contains(point);
    final slot = inside ? slotAt(point, tab) : null;
    // Keep the destination gap stable until the drop has been hit-tested.
    final target = _hovered;
    _hovered = null;
    cancel();
    if (slot != null) {
      controller.reorder(tab, slot);
    } else if (!inside || point.dy > kDesktopRemoteTabBarHeight + kTouchSlop) {
      await onDetach(tab, point, !inside);
    }
    if (target != null && _hovered != target) {
      DesktopMultiWindow.invokeMethod(target, kWindowEventTabPreview, null);
    }
  }
}
