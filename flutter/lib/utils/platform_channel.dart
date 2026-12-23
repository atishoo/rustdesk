import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/main.dart';
import 'package:flutter_hbb/common.dart';

enum SystemWindowTheme { light, dark }

/// The platform channel for capylink.
class RdPlatformChannel {
  RdPlatformChannel._();

  static final RdPlatformChannel _windowUtil = RdPlatformChannel._();

  static RdPlatformChannel get instance => _windowUtil;

  final MethodChannel _hostMethodChannel =
      MethodChannel("org.capylink.capylink/host");

  // Each desktop window runs its own isolate. Only a change in the header
  // geometry needs to cross the platform channel.
  double? _windowButtonCenter;

  void alignWindowButtons(double height, {double top = 0}) {
    if (!isMacOS) return;
    final center = top + height / 2;
    if (_windowButtonCenter == center) return;
    _windowButtonCenter = center;
    _hostMethodChannel.invokeMethod<void>('setWindowButtonCenter', center);
  }

  // [] hides the preview, [x, y] moves it, and the first update also
  // carries the width, height and premultiplied RGBA pixels.
  Future<void> updateTabPreview(List args) =>
      _hostMethodChannel.invokeMethod<void>('updateTabPreview', args);

  Future<void> showMinimizedInactive() =>
      _hostMethodChannel.invokeMethod('showMinimizedInactive');

  Future<void> showChatBubbleInactive() =>
      _hostMethodChannel.invokeMethod('showChatBubbleInactive');

  final MethodChannel _shortcutsInhibitChannel =
      MethodChannel("org.capylink.capylink/shortcuts_inhibit");

  /// Let this sub-window inhibit compositor shortcuts on Wayland while it has
  /// focus.
  Future<void> enableShortcutsInhibit() async {
    if (!isLinux) return;
    try {
      await _shortcutsInhibitChannel.invokeMethod("enable");
    } on MissingPluginException {
      // Builds without HAS_KEYBOARD_SHORTCUTS_INHIBIT register no channel.
    }
  }

  /// Bump the position of the mouse cursor, if applicable
  Future<bool> bumpMouse({required int dx, required int dy}) async {
    // No debug output; this call is too chatty.

    bool? result = await _hostMethodChannel
        .invokeMethod("bumpMouse", {"dx": dx, "dy": dy});

    return result ?? false;
  }

  /// Change the theme of the system window
  Future<void> changeSystemWindowTheme(SystemWindowTheme theme) {
    assert(isMacOS);
    if (kDebugMode) {
      print(
          "[Window ${kWindowId ?? 'Main'}] change system window theme to ${theme.name}");
    }
    return _hostMethodChannel
        .invokeMethod("setWindowTheme", {"themeName": theme.name});
  }

  /// Terminate .app manually.
  Future<void> terminate() {
    assert(isMacOS);
    return _hostMethodChannel.invokeMethod("terminate");
  }
}
