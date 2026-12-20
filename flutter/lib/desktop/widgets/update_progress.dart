import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:get/get.dart' show Obx;
import 'package:url_launcher/url_launcher.dart';

import '../capylink_ui/main_window.dart';
import '../capylink_ui/menu.dart';
import '../capylink_ui/session_dialog.dart';

const _eventKeyUpdateMe = 'update-me';

class UpdateNotice extends StatefulWidget {
  final bool dismissible;
  const UpdateNotice({super.key, this.dismissible = true});

  @override
  State<UpdateNotice> createState() => _UpdateNoticeState();
}

class _UpdateNoticeState extends State<UpdateNotice> {
  String? _dismissed;

  @override
  Widget build(BuildContext context) {
    final palette = CapyLinkMenu(context);
    return Obx(() {
      final url = stateGlobal.updateUrl.value;
      if (url.isEmpty ||
          _dismissed == url ||
          bind.isCustomClient() ||
          !bind.mainUriPrefixSync().contains('capylink') ||
          bind.mainGetBuildinOption(key: kOptionHideHelpCards) == 'Y') {
        return const SizedBox.shrink();
      }
      final update = (isWindows || isMacOS) && bind.mainIsInstalled();
      final label =
          '${translate(update ? 'Update' : 'Download')} ${bind.mainGetNewVersion()}';
      return Material(
        color: palette.highlight,
        borderRadius: capyButtonCorners,
        clipBehavior: Clip.antiAlias,
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Flexible(
            child: TextButton.icon(
              onPressed: () {
                if (update) {
                  handleUpdate(url);
                } else {
                  launchUrl(Uri.parse('https://rustdesk.com/download'));
                }
              },
              style: TextButton.styleFrom(
                foregroundColor: palette.accent,
                minimumSize: const Size(0, 32),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                textStyle: palette.theme.textTheme.bodyMedium,
              ),
              icon: const Icon(Icons.cloud_download_outlined, size: 17),
              label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          ),
          if (widget.dismissible)
            IconButton(
              mouseCursor: WidgetStateMouseCursor.clickable,
              splashRadius: 14,
              tooltip: translate('Close'),
              onPressed: () => setState(() => _dismissed = url),
              icon: const Icon(Icons.close_rounded, size: 15),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints.tightFor(width: 30, height: 32),
              color: palette.accent,
            ),
        ]),
      );
    });
  }
}

Future<void> _handleUpdateMe(
    String releasePageUrl, Map<String, dynamic> evt) async {
  platformFFI.unregisterEventHandler(_eventKeyUpdateMe, _eventKeyUpdateMe);
  if (evt.containsKey('error')) {
    _showUpdateError(releasePageUrl, evt['error'] as String);
  }
}

Future<void> handleUpdate(String releasePageUrl) async {
  final dialogClosed = _showVerifyingUpdate();
  final String? downloadUrl;
  try {
    downloadUrl = await waitForUpdateVerification(
      bind.mainGetCommon(key: 'verified-download-url-$releasePageUrl'),
      dialogClosed,
    );
  } catch (error) {
    _showUpdateError(releasePageUrl, error.toString());
    return;
  }
  if (downloadUrl == null) {
    return;
  }
  final verifiedDownloadUrl = downloadUrl;
  if (downloadUrl.startsWith('error:')) {
    _showUpdateError(releasePageUrl, downloadUrl.replaceFirst('error:', ''));
    return;
  }

  SimpleWrapper downloadId = SimpleWrapper('');
  SimpleWrapper<VoidCallback> onCanceled = SimpleWrapper(() {});
  gFFI.dialogManager.dismissAll();
  gFFI.dialogManager.show((setState, close, context) {
    return CapyLinkSessionDialog(
        title: translate('Downloading {$appName}'),
        icon: Icons.cloud_download_outlined,
        children: [
          UpdateProgress(
              releasePageUrl, verifiedDownloadUrl, downloadId, onCanceled),
        ],
        actions: [
          dialogButton('Cancel', onPressed: () async {
            onCanceled.value();
            await bind.mainSetCommon(
                key: 'cancel-downloader', value: downloadId.value);
            // Wait for the downloader to be removed.
            for (int i = 0; i < 10; i++) {
              await Future.delayed(const Duration(milliseconds: 300));
              final isCanceled = 'error:Downloader not found' ==
                  await bind.mainGetCommon(
                      key: 'download-data-${downloadId.value}');
              if (isCanceled) {
                break;
              }
            }
            close();
          }, isOutline: true),
        ]);
  });
}

Future<T?> waitForUpdateVerification<T extends Object>(
  Future<T> verification,
  Future<void> dialogClosed,
) async {
  final dialogClosedMarker = Object();
  final result = await Future.any<Object>([
    verification.then<Object>((value) => value),
    dialogClosed.then<Object>((_) => dialogClosedMarker),
  ]);
  return identical(result, dialogClosedMarker) ? null : result as T;
}

Future<void> _showVerifyingUpdate() async {
  gFFI.dialogManager.dismissAll();
  await gFFI.dialogManager.show<void>(
    (setState, close, context) => CapyLinkSessionDialog(
      title: translate('Preparing for installation ...'),
      icon: Icons.verified_user_outlined,
      progress: true,
      actions: [
        dialogButton('Close', onPressed: close, isOutline: true),
      ],
      onCancel: close,
    ),
    tag: 'verifying-update',
  );
}

void _showUpdateError(String releasePageUrl, String error,
    {bool retry = false}) {
  final manager = gFFI.dialogManager;
  manager.dismissAll();
  manager.show(
    (setState, close, context) => CapyLinkSessionDialog(
      title: translate('Error'),
      icon: Icons.error_outline_rounded,
      error: true,
      children: [createDialogContent(msgboxText(error))],
      actions: [
        dialogButton('Close', onPressed: close, isOutline: true),
        if (releasePageUrl.startsWith('http'))
          dialogButton('Download', isOutline: retry, onPressed: () {
            launchUrl(Uri.parse(releasePageUrl));
            if (retry) close();
          }),
        if (retry)
          dialogButton('Retry', onPressed: () {
            close();
            handleUpdate(releasePageUrl);
          }),
      ],
      onCancel: close,
    ),
    tag: 'update-error',
  );
}

class UpdateProgress extends StatefulWidget {
  final String releasePageUrl;
  final String downloadUrl;
  final SimpleWrapper downloadId;
  final SimpleWrapper onCanceled;
  UpdateProgress(
      this.releasePageUrl, this.downloadUrl, this.downloadId, this.onCanceled,
      {Key? key})
      : super(key: key);

  @override
  State<UpdateProgress> createState() => UpdateProgressState();
}

class UpdateProgressState extends State<UpdateProgress> {
  Timer? _timer;
  int? _totalSize;
  int _downloadedSize = 0;
  bool _downloadFinished = false;
  int _getDataFailedCount = 0;
  final String _eventKeyDownloadNewVersion = 'download-new-version';

  @override
  void initState() {
    super.initState();
    widget.onCanceled.value = () {
      cancelQueryTimer();
    };
    platformFFI.registerEventHandler(_eventKeyDownloadNewVersion,
        _eventKeyDownloadNewVersion, handleDownloadNewVersion,
        replace: true);
    bind.mainSetCommon(key: 'download-new-version', value: widget.downloadUrl);
  }

  @override
  void dispose() {
    cancelQueryTimer();
    platformFFI.unregisterEventHandler(
        _eventKeyDownloadNewVersion, _eventKeyDownloadNewVersion);
    platformFFI.unregisterEventHandler(_eventKeyUpdateMe, _eventKeyUpdateMe);
    super.dispose();
  }

  void cancelQueryTimer() {
    _timer?.cancel();
    _timer = null;
  }

  Future<void> handleDownloadNewVersion(Map<String, dynamic> evt) async {
    if (evt.containsKey('id')) {
      widget.downloadId.value = evt['id'] as String;
      _timer = Timer.periodic(const Duration(milliseconds: 300), (timer) {
        _updateDownloadData();
      });
    } else {
      _onError();
    }
  }

  void _onError() {
    cancelQueryTimer();
    _showUpdateError(widget.releasePageUrl, 'download-new-version-failed-tip',
        retry: true);
  }

  void _updateDownloadData() {
    String err = '';
    String downloadData =
        bind.mainGetCommonSync(key: 'download-data-${widget.downloadId.value}');
    if (downloadData.startsWith('error:')) {
      err = downloadData.substring('error:'.length);
    } else {
      try {
        jsonDecode(downloadData).forEach((key, value) {
          if (key == 'total_size') {
            if (value != null && value is int) {
              _totalSize = value;
            }
          } else if (key == 'downloaded_size') {
            _downloadedSize = value as int;
          } else if (key == 'finished') {
            _downloadFinished = value as bool;
          } else if (key == 'error') {
            if (value != null) {
              err = value.toString();
            }
          }
        });
      } catch (e) {
        _getDataFailedCount += 1;
        debugPrint(
            'Failed to get download data ${widget.downloadUrl}, error $e');
        if (_getDataFailedCount > 3) {
          err = e.toString();
        }
      }
    }
    if (err != '') {
      _onError();
    } else {
      if (_downloadFinished &&
          _totalSize != null &&
          _downloadedSize >= _totalSize!) {
        cancelQueryTimer();
        bind.mainSetCommon(
            key: 'remove-downloader', value: widget.downloadId.value);
        if (_totalSize == 0) {
          _onError();
        } else {
          setState(() {});
          updateMsgBox();
        }
      } else {
        setState(() {});
      }
    }
  }

  void updateMsgBox() {
    final releasePageUrl = widget.releasePageUrl;
    final downloadUrl = widget.downloadUrl;
    msgBox(
      gFFI.sessionId,
      'custom-nocancel',
      '{$appName} Update',
      '{$appName}-to-update-tip',
      '',
      gFFI.dialogManager,
      desktopIcon: Icons.system_update_alt_rounded,
      onSubmit: () async {
        platformFFI.registerEventHandler(_eventKeyUpdateMe, _eventKeyUpdateMe,
            (evt) => _handleUpdateMe(releasePageUrl, evt),
            replace: true);
        try {
          await bind.mainSetCommon(key: 'update-me', value: downloadUrl);
        } catch (error) {
          platformFFI.unregisterEventHandler(
              _eventKeyUpdateMe, _eventKeyUpdateMe);
          _showUpdateError(releasePageUrl, error.toString());
        }
      },
      submitTimeout: 5,
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = CapyLinkMenu(context);
    final total = _totalSize ?? 0;
    final progress =
        total > 0 ? (_downloadedSize / total).clamp(0.0, 1.0).toDouble() : null;
    final downloaded = readableFileSize(_downloadedSize.toDouble());
    return Column(mainAxisSize: MainAxisSize.min, children: [
      LinearProgressIndicator(
        value: progress,
        minHeight: 4,
        borderRadius: capyButtonCorners,
        color: palette.accent,
        backgroundColor: palette.highlight,
      ),
      if (progress != null || _downloadedSize > 0) ...[
        const SizedBox(height: 10),
        Row(children: [
          Expanded(
            child: Text(
              progress == null
                  ? downloaded
                  : '$downloaded / ${readableFileSize(total.toDouble())}',
              style: TextStyle(
                  fontSize: 13,
                  color:
                      palette.dark ? Colors.white70 : const Color(0xff596579)),
            ),
          ),
          if (progress != null)
            Text('${(progress * 100).floor()}%',
                style: TextStyle(
                    color: palette.accent, fontWeight: FontWeight.w600)),
        ]),
      ],
    ]);
  }
}
