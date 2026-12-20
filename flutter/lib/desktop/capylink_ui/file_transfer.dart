import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../common/widgets/dialog.dart';
import '../../models/cm_file_model.dart';
import '../../models/file_model.dart';
import 'main_window.dart';
import 'menu.dart';
import 'session_dialog.dart';
import 'settings.dart';

Color transferMuted(CapyLinkMenu palette) =>
    palette.dark ? Colors.white60 : const Color(0xff687384);

Color transferSurface(CapyLinkMenu palette) =>
    palette.dark ? const Color(0xff212329) : const Color(0xfff6f8fb);

Widget fileTool(
    BuildContext context, IconData icon, String label, VoidCallback? onPressed,
    {bool danger = false}) {
  final palette = CapyLinkMenu(context);
  return IconButton(
    mouseCursor: WidgetStateMouseCursor.clickable,
    tooltip: translate(label),
    icon: Icon(icon, size: 18),
    constraints: const BoxConstraints.tightFor(width: 30, height: 30),
    padding: EdgeInsets.zero,
    splashRadius: 15,
    color: palette.dark ? Colors.white70 : const Color(0xff464f5d),
    onPressed: onPressed,
    style: IconButton.styleFrom(
      shape: const RoundedRectangleBorder(borderRadius: capyButtonCorners),
      minimumSize: const Size(30, 30),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      hoverColor: danger ? palette.danger.withAlpha(24) : palette.highlight,
    ),
  );
}

Widget fileGlyph(Entry entry) {
  if (entry.isDrive) return const Icon(Icons.storage_rounded, size: 19);
  if (entry.isDirectory) {
    return const Icon(Icons.folder_rounded, color: Color(0xfff6b840), size: 21);
  }
  final (icon, color) = switch (entry.name.split('.').last.toLowerCase()) {
    'pdf' => (Icons.picture_as_pdf_rounded, const Color(0xffdb524a)),
    'xls' || 'xlsx' || 'csv' => (
        Icons.table_chart_rounded,
        const Color(0xff15a273)
      ),
    'doc' || 'docx' || 'rtf' => (
        Icons.article_rounded,
        const Color(0xff407ce8)
      ),
    'ppt' || 'pptx' => (Icons.slideshow_rounded, const Color(0xffed8246)),
    'gif' || 'png' || 'jpg' || 'jpeg' || 'webp' || 'svg' || 'heic' => (
        Icons.image_rounded,
        const Color(0xff5395e9)
      ),
    'zip' || '7z' || 'tar' || 'gz' || 'rar' => (
        Icons.folder_zip_rounded,
        const Color(0xffc58b43)
      ),
    'mp4' || 'mkv' || 'mov' || 'mp3' || 'wav' => (
        Icons.play_circle_rounded,
        const Color(0xff8868d8)
      ),
    _ => (Icons.insert_drive_file_outlined, const Color(0xff8895a6)),
  };
  return Icon(icon, color: color, size: 18);
}

Widget transferQueue(BuildContext context, JobController controller) {
  final palette = CapyLinkMenu(context);
  final jobs = controller.jobTable;
  return ColoredBox(
    color: transferSurface(palette),
    child: Column(children: [
      SizedBox(
          height: 64,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18),
            child: Row(children: [
              Icon(Icons.swap_vert_rounded, size: 21, color: palette.accent),
              const SizedBox(width: 8),
              Flexible(
                  child: Text(translate('Transfer tasks'),
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 16, fontWeight: FontWeight.w600))),
              const SizedBox(width: 8),
              Obx(() => Text(jobs.length.toString(),
                  style: TextStyle(color: transferMuted(palette)))),
            ]),
          )),
      Expanded(
          child: Obx(() => jobs.isEmpty
              ? _emptyJobs(palette)
              : ListView.builder(
                  primary: false,
                  padding:
                      const EdgeInsets.only(left: 12, right: 12, bottom: 12),
                  itemCount: jobs.length,
                  itemBuilder: (context, index) {
                    final job = jobs[index];
                    final transfer = job.type == JobType.transfer;
                    final sending = !job.isRemoteToLocal;
                    return Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        decoration: BoxDecoration(
                          color: palette.dark
                              ? const Color(0xff2a2c33)
                              : Colors.white,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: palette.border),
                        ),
                        child: _transferRow(palette,
                            path: job.jobName,
                            action: transfer
                                ? (sending ? 'Send' : 'Receive files')
                                : 'Delete',
                            state: job.state,
                            status: job.display(),
                            detail: job.getStatus(),
                            error: job.err,
                            progress:
                                transfer && job.state == JobState.inProgress
                                    ? job.percent
                                    : null,
                            speed: job.recvJobRes ? job.speed : null,
                            actions: [
                              if (job.state == JobState.paused)
                                fileTool(
                                    context,
                                    Icons.play_arrow_rounded,
                                    'Resume',
                                    () => controller.resumeJob(job.id)),
                              fileTool(
                                  context,
                                  Icons.close_rounded,
                                  job.state == JobState.inProgress ||
                                          job.state == JobState.paused
                                      ? 'Cancel'
                                      : 'Delete', () {
                                jobs.remove(job);
                                controller.cancelJob(job.id);
                              }, danger: true),
                            ]));
                  },
                ))),
    ]),
  );
}

// The receiving side exposes a read-only log, scoped by the connection manager.
Widget incomingTransferLog(BuildContext context) {
  final jobs = gFFI.cmFileModel.currentJobTable;
  final palette = CapyLinkMenu(context);
  return Obx(() => jobs.isEmpty
      ? _emptyJobs(palette)
      : ListView.separated(
          primary: false,
          itemCount: jobs.length,
          separatorBuilder: (_, __) =>
              Divider(height: 1, color: palette.border),
          itemBuilder: (context, index) {
            final job = jobs[index];
            final action = switch (job.action) {
              CmFileAction.remoteToLocal => 'Send',
              CmFileAction.localToRemote => 'Receive files',
              CmFileAction.remove => 'Delete',
              CmFileAction.createDir => 'Create Folder',
              CmFileAction.rename => 'Rename',
              CmFileAction.none => '',
            };
            final active =
                job.totalSize > 0 && job.state == JobState.inProgress;
            return _transferRow(palette,
                path: job.fileName,
                action: action,
                state: job.state,
                status: job.isTransfer() ? job.display() : '',
                error: job.err,
                detail: job.totalSize > 0
                    ? '${translate('Total')} ${readableFileSize(job.totalSize.toDouble())}'
                    : '',
                progress: active ? job.finishedSize / job.totalSize : null,
                speed: active ? job.speed : null);
          },
        ));
}

Widget _emptyJobs(CapyLinkMenu palette) => Center(
        child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.inbox_outlined, size: 44, color: palette.inputBorder),
        const SizedBox(height: 10),
        Text(translate('No transfers in progress'),
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: transferMuted(palette))),
      ],
    ));

Widget _transferRow(
  CapyLinkMenu palette, {
  required String path,
  required String action,
  required JobState state,
  required String status,
  required String detail,
  required String error,
  double? progress,
  double? speed,
  List<Widget> actions = const [],
}) {
  final muted = transferMuted(palette);
  final green =
      palette.dark ? const Color(0xff5fd8b1) : const Color(0xff008b68);
  final (icon, color) = switch (action) {
    'Send' => (Icons.arrow_upward_rounded, palette.accent),
    'Receive files' => (Icons.arrow_downward_rounded, green),
    'Delete' => (Icons.delete_outline_rounded, palette.danger),
    'Rename' => (Icons.edit_outlined, palette.accent),
    'Create Folder' => (Icons.create_new_folder_outlined, palette.accent),
    _ => (Icons.insert_drive_file_outlined, muted),
  };
  final name = path.split(RegExp(r'[/\\]')).last;
  final failed = state == JobState.error && error != 'cancel';
  final label = state == JobState.paused ? translate('Paused') : status;
  final message = failed && error.isNotEmpty
      ? msgboxText(error)
      : progress != null && detail.isEmpty && speed == null
          ? translate('Waiting')
          : detail;
  progress = progress?.clamp(0.0, 1.0);
  final info = TextStyle(color: muted, fontSize: 12);
  return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Tooltip(
              message: translate(action),
              child: Icon(icon, size: 18, color: color)),
          const SizedBox(width: 6),
          Expanded(
              child: Tooltip(
                  message: path,
                  child: Text(actions.isEmpty || name.isEmpty ? path : name,
                      style: const TextStyle(
                          fontSize: 14, fontWeight: FontWeight.w600),
                      overflow: TextOverflow.ellipsis,
                      maxLines: actions.isEmpty ? 2 : 1))),
          ...actions,
        ]),
        const SizedBox(height: 4),
        Padding(
            padding: const EdgeInsets.only(right: 5),
            child: Row(children: [
              if (actions.isEmpty && action.isNotEmpty)
                Text('${translate(action)}  ',
                    style: info.copyWith(color: color)),
              if (progress == null && label.isNotEmpty)
                Text('$label  ',
                    style: info.copyWith(
                        color: failed
                            ? palette.danger
                            : state == JobState.done && error.isEmpty
                                ? green
                                : muted)),
              Expanded(
                  child: Tooltip(
                      message: message,
                      child: Text(message,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: info))),
            ])),
        if (progress != null) ...[
          const SizedBox(height: 11),
          Padding(
              padding: const EdgeInsets.only(right: 6),
              child: LinearProgressIndicator(
                  value: progress,
                  minHeight: 4,
                  borderRadius: capyButtonCorners,
                  color: color,
                  backgroundColor: palette.border)),
          const SizedBox(height: 7),
          Row(children: [
            Text('${(progress * 100).round()}%',
                style:
                    info.copyWith(color: color, fontWeight: FontWeight.w600)),
            const SizedBox(width: 6),
            if (speed != null)
              Expanded(
                  child: Text('${readableFileSize(speed)}/s',
                      style: info,
                      textAlign: TextAlign.end,
                      overflow: TextOverflow.ellipsis)),
            const SizedBox(width: 6),
          ]),
        ]
      ]));
}

Widget fileNameDialog(
  OverlayDialogManager manager, {
  required bool local,
  required bool rename,
  required TextEditingController name,
  required String? error,
  required VoidCallback submit,
  required VoidCallback cancel,
}) {
  final action = rename ? 'Rename' : 'Create Folder';
  return CapyLinkSessionDialog(
    manager: local ? null : manager,
    title: translate(action),
    icon: rename ? Icons.edit_outlined : Icons.create_new_folder_outlined,
    children: [
      DialogTextField(
          controller: name,
          title: translate('Name'),
          hintText: rename ? null : translate('Please enter the folder name'),
          errorText: error),
    ],
    actions: [
      dialogButton('Cancel', onPressed: cancel, isOutline: true),
      dialogButton(action, onPressed: submit),
    ],
    onSubmit: submit,
    onCancel: cancel,
  );
}

Widget fileConfirmDialog(
  BuildContext context, {
  required OverlayDialogManager? manager,
  required String title,
  required String content,
  required bool remember,
  required ValueChanged<bool>? onRemember,
  required VoidCallback submit,
  required VoidCallback cancel,
  VoidCallback? skip,
  bool identical = false,
}) {
  final palette = CapyLinkMenu(context);
  final deleting = skip == null;
  return CapyLinkSessionDialog(
    manager: manager,
    title: title,
    icon: deleting ? Icons.delete_outline_rounded : Icons.file_copy_outlined,
    error: deleting,
    children: [
      if (!deleting) ...[
        Text(translate('This file exists, skip or overwrite this file?')),
        const SizedBox(height: 12),
      ],
      Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
              color: transferSurface(palette), borderRadius: capyButtonCorners),
          child: SelectableText(content,
              style: const TextStyle(fontSize: 14, height: 1.5))),
      if (deleting) ...[
        const SizedBox(height: 12),
        Text(translate('This is irreversible!'),
            style: TextStyle(color: palette.danger)),
      ],
      if (identical) ...[
        const SizedBox(height: 12),
        capyLinkSessionTip(context, 'identical_file_tip'),
      ],
      if (onRemember != null) ...[
        const SizedBox(height: 8),
        CapyLinkSecurityOption(
            label: 'Do this for all conflicts',
            icon: Icons.done_all_rounded,
            value: remember,
            onChanged: onRemember),
      ],
    ],
    actions: [
      dialogButton('Cancel', onPressed: cancel, isOutline: true),
      if (skip != null) dialogButton('Skip', onPressed: skip, isOutline: true),
      dialogButton(deleting ? 'Delete' : 'Overwrite',
          onPressed: submit,
          buttonStyle: deleting
              ? ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xffd54941))
              : null),
    ],
    onSubmit: submit,
    onCancel: cancel,
  );
}
