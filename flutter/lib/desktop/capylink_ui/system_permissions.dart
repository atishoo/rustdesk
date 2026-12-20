import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../common.dart';
import '../../models/platform_model.dart';
import 'main_window.dart';
import 'menu.dart';
import 'settings.dart';

// The home page stays mounted while settings are open. Share its status poll.
final macPermissions = readMacPermissions().obs;

({bool screen, bool control, bool input}) readMacPermissions() {
  final outgoing = bind.isOutgoingOnly();
  return (
    screen: outgoing || bind.mainIsCanScreenRecording(prompt: false),
    control: outgoing || bind.mainIsProcessTrusted(prompt: false),
    input: bind.mainIsCanInputMonitoring(prompt: false),
  );
}

class SystemPermissions extends StatefulWidget {
  const SystemPermissions({super.key});

  @override
  State<SystemPermissions> createState() => _SystemPermissionsState();
}

class _SystemPermissionsState extends State<SystemPermissions>
    with WidgetsBindingObserver {
  final _outgoing = bind.isOutgoingOnly();
  PermissionAuthorizeType? _microphone;
  PermissionAuthorizeType? _camera;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    macPermissions.value = readMacPermissions();
    try {
      final microphone = await osxMediaPermission(camera: false);
      final camera = _outgoing ? null : await osxMediaPermission(camera: true);
      if (!mounted) return;
      setState(() {
        _microphone = microphone;
        _camera = camera;
      });
    } on PlatformException {
      if (mounted) showToast(translate('Not available'));
    }
  }

  Future<void> _openSettings(String pane) async {
    final uri = Uri.parse(
        'x-apple.systempreferences:com.apple.preference.security?Privacy_$pane');
    if (!await launchUrl(uri) && mounted) showToast(translate('Not available'));
  }

  Future<void> _requestMedia(bool camera) async {
    final status = camera ? _camera : _microphone;
    if (status == PermissionAuthorizeType.denied) {
      await _openSettings(camera ? 'Camera' : 'Microphone');
      return;
    }
    try {
      await osxRequestMedia(camera: camera);
      if (mounted) await _refresh();
    } on PlatformException {
      if (mounted) showToast(translate('Not available'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = CapyLinkMenu(context);
    final muted = palette.dark ? Colors.white60 : const Color(0xff677283);
    final green =
        palette.dark ? const Color(0xff56d7ad) : const Color(0xff00875a);

    Widget item(IconData icon, String name, String detail, bool granted,
        VoidCallback request) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(children: [
          Icon(icon, size: 21, color: muted),
          const SizedBox(width: 14),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(translate(name),
                  style: const TextStyle(
                      fontSize: 15, fontWeight: FontWeight.w500)),
              const SizedBox(height: 5),
              Text(translate(detail),
                  style: TextStyle(fontSize: 13, height: 1.45, color: muted)),
            ]),
          ),
          const SizedBox(width: 14),
          if (granted)
            Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.check_circle_outline_rounded, size: 17, color: green),
              const SizedBox(width: 5),
              Text(translate('Granted'), style: TextStyle(color: green)),
            ])
          else
            TextButton(
              style: TextButton.styleFrom(
                minimumSize: const Size(76, 32),
                visualDensity: VisualDensity.standard,
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                textStyle: palette.theme.textTheme.bodyMedium
                    ?.copyWith(height: 1.4, fontWeight: FontWeight.w500),
                foregroundColor: palette.accent,
                backgroundColor: palette.highlight,
                shape: const RoundedRectangleBorder(
                    borderRadius: capyButtonCorners),
              ),
              onPressed: request,
              child: Text(translate('Grant access')),
            ),
        ]),
      );
    }

    return Obx(() {
      final access = macPermissions.value;
      return ListView(padding: const EdgeInsets.only(bottom: 20), children: [
        CapyLinkSettingsSection(
          title: translate('Remote desktop'),
          action: Row(mainAxisSize: MainAxisSize.min, children: [
            TextButton.icon(
              style: TextButton.styleFrom(
                  textStyle: palette.theme.textTheme.bodyMedium),
              onPressed: () =>
                  launchUrl(Uri.parse(translate('doc_mac_permission'))),
              icon: const Icon(Icons.help_outline_rounded, size: 17),
              label: Text(translate('Help')),
            ),
            capyIconButton(
                tooltip: translate('Refresh permissions'),
                onPressed: _refresh,
                color: muted,
                icon: Icons.refresh_rounded),
          ]),
          children: [
            if (!_outgoing) ...[
              item(
                  Icons.desktop_windows_outlined,
                  'Screen Capture',
                  'Share this screen during remote sessions.',
                  access.screen, () {
                bind.mainIsCanScreenRecording(prompt: true);
                _openSettings('ScreenCapture');
              }),
              item(
                  Icons.accessibility_new_rounded,
                  'Accessibility',
                  'Allow remote keyboard and mouse control.',
                  access.control, () {
                bind.mainIsProcessTrusted(prompt: true);
                _openSettings('Accessibility');
              }),
            ],
            item(
                Icons.keyboard_outlined,
                'Input Monitoring',
                'Send local keystrokes to the remote device.',
                access.input, () {
              bind.mainIsCanInputMonitoring(prompt: true);
            }),
          ],
        ),
        if (_microphone != null || _camera != null)
          CapyLinkSettingsSection(
            title: translate('Optional permissions'),
            children: [
              if (_microphone != null)
                item(
                    Icons.mic_none_rounded,
                    'Microphone',
                    'Use this microphone for voice calls.',
                    _microphone == PermissionAuthorizeType.authorized,
                    () => _requestMedia(false)),
              if (_camera != null)
                item(
                    Icons.videocam_outlined,
                    'Camera',
                    'Share this camera during camera sessions.',
                    _camera == PermissionAuthorizeType.authorized,
                    () => _requestMedia(true)),
            ],
          ),
      ]);
    });
  }
}
