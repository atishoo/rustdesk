import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:path/path.dart' as path;

import '../capylink_ui/menu.dart';
import '../capylink_ui/session_dialog.dart';

const _nonemptyDirectoryWarning = 'install-directory-not-empty-tip';

Future<bool> confirmInstallDirectory(BuildContext context,
    {required String targetPath}) async {
  try {
    final needsWarning = await _needsDirectoryWarning(targetPath);
    if (!context.mounted) return false;
    if (!needsWarning) return true;
    return await _showDirectoryDialog(
        context, '${translate(_nonemptyDirectoryWarning)}\n$targetPath');
  } on FileSystemException catch (error) {
    debugPrint('Failed to inspect installation directory: $error');
    if (context.mounted) {
      await _showDirectoryDialog(context, error.toString(), isError: true);
    }
    return false;
  }
}

Future<bool> _needsDirectoryWarning(String directoryPath) async {
  if (bind.mainIsInstalled() &&
      path.equals(directoryPath, bind.installInstallPath())) {
    return false;
  }
  final directory = Directory(directoryPath);
  return await directory.exists() &&
      !await directory.list(followLinks: false).isEmpty;
}

Future<bool> _showDirectoryDialog(BuildContext context, String message,
    {bool isError = false}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => CapyLinkSessionDialog(
      title: translate(isError ? 'Error' : 'Warning'),
      icon: isError ? Icons.error_outline_rounded : Icons.warning_amber_rounded,
      error: true,
      onCancel: () => Navigator.of(dialogContext).pop(false),
      children: [SelectableText(message)],
      actions: [
        dialogButton(isError ? 'OK' : 'Cancel',
            isOutline: !isError,
            onPressed: () => Navigator.of(dialogContext).pop(false)),
        if (!isError)
          dialogButton('Continue',
              buttonStyle: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xffd54941)),
              onPressed: () => Navigator.of(dialogContext).pop(true)),
      ],
    ),
  );
  return confirmed == true;
}

class InstallDirectoryWarning extends StatefulWidget {
  InstallDirectoryWarning({required this.directoryPath})
      : super(key: ValueKey(directoryPath));

  final String directoryPath;

  @override
  State<InstallDirectoryWarning> createState() =>
      _InstallDirectoryWarningState();
}

class _InstallDirectoryWarningState extends State<InstallDirectoryWarning> {
  late final Future<bool> _needsWarning =
      _needsDirectoryWarning(widget.directoryPath);

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<bool>(
      future: _needsWarning,
      builder: (context, snapshot) {
        if (!snapshot.hasError && snapshot.data != true) {
          return const SizedBox.shrink();
        }
        final palette = CapyLinkMenu(context);
        final color = snapshot.hasError
            ? palette.danger
            : palette.dark
                ? Colors.orange.shade300
                : const Color(0xffa45100);
        return Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(Icons.warning_amber_rounded, color: color, size: 18),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                  snapshot.hasError
                      ? '${translate('Error')}: ${snapshot.error}'
                      : translate(_nonemptyDirectoryWarning),
                  style: TextStyle(color: color, fontSize: 13, height: 1.5)),
            ),
          ]),
        );
      },
    );
  }
}
