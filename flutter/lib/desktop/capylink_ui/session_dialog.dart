import 'dart:math' show min;

import 'package:flutter/material.dart';

import '../../common.dart';
import '../../common/formatter/id_formatter.dart';
import 'main_window.dart';
import 'menu.dart';

/// Each tab uses its own target and overlay, even when another tab is selected.
class CapyLinkSessionDialog extends StatelessWidget {
  // A window-wide confirmation has no single remote target.
  final OverlayDialogManager? manager;
  final String title;
  final IconData icon;
  final List<Widget> children;
  final List<Widget> actions;
  final VoidCallback? onSubmit;
  final VoidCallback? onCancel;
  final bool progress;
  final bool error;

  const CapyLinkSessionDialog({
    super.key,
    this.manager,
    required this.title,
    required this.icon,
    required this.actions,
    this.children = const [],
    this.onSubmit,
    this.onCancel,
    this.progress = false,
    this.error = false,
  });

  @override
  Widget build(BuildContext context) {
    const width = 380.0;
    final palette = CapyLinkMenu(context);
    final color = error ? palette.danger : palette.accent;
    final session = manager?.session?.target;
    final waitingForVideo = desktopType == DesktopType.remote ||
        desktopType == DesktopType.viewCamera;
    final connecting = session != null &&
        (!session.ffiModel.pi.isSet.value ||
            (waitingForVideo && session.ffiModel.waitForFirstImage.value));
    final inlineAction = connecting &&
        progress &&
        children.isEmpty &&
        actions.length == 1 &&
        MediaQuery.sizeOf(context).width >= 520;
    // A qualified connection target can include a server key in its query.
    final target = formatID((session?.id ?? '').split('?').first);
    final dialog = CustomAlertDialog(
      title: Row(children: [
        Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
              color: color.withAlpha(palette.dark ? 43 : 22),
              borderRadius: BorderRadius.circular(8)),
          child: Icon(icon, color: color, size: 24),
        ),
        const SizedBox(width: 12),
        Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title),
          if (target.isNotEmpty) ...[
            const SizedBox(height: 3),
            Tooltip(
              message: target,
              child: Text('${translate("Remote ID")}  $target',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: palette.theme.textTheme.bodyMedium?.copyWith(
                      fontSize: 14,
                      color: palette.dark
                          ? Colors.white70
                          : const Color(0xff596579))),
            ),
          ],
        ])),
        if (inlineAction)
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 16),
            child: actions.single,
          ),
        if (onCancel != null && onSubmit != null)
          capyIconButton(
            tooltip: translate('Close'),
            onPressed: onCancel,
            icon: Icons.close_rounded,
            color: palette.dark ? Colors.white70 : Colors.black54,
          ),
      ]),
      contentBoxConstraints: const BoxConstraints.tightFor(width: width),
      content: SliderTheme(
        data: SliderTheme.of(context).copyWith(
          trackHeight: 4,
          activeTrackColor: palette.accent,
          inactiveTrackColor: palette.border,
          activeTickMarkColor: Colors.transparent,
          inactiveTickMarkColor: Colors.transparent,
          thumbColor: palette.accent,
          overlayColor: palette.highlight,
          thumbShape:
              const RoundSliderThumbShape(enabledThumbRadius: 7, elevation: 1),
        ),
        child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ...children,
              if (progress) ...[
                if (children.isNotEmpty) const SizedBox(height: 16),
                ClipRRect(
                  borderRadius: capyButtonCorners,
                  child: LinearProgressIndicator(
                      minHeight: 3,
                      color: color,
                      backgroundColor: palette.highlight),
                ),
              ],
            ]),
      ),
      actions: inlineAction ? null : actions,
      onSubmit: onSubmit,
      onCancel: onCancel,
    );

    // Leave the existing remote picture visible for in-session prompts.
    if (!connecting) return dialog;
    final sky = localPaneColor(context);
    return Stack(fit: StackFit.expand, children: [
      DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              palette.dark ? const Color(0xff101923) : const Color(0xffeff8ff),
              sky
            ],
            stops: const [0, .58],
          ),
        ),
        child: LayoutBuilder(builder: (context, size) {
          final space = (size.maxWidth - width) / 2 - MyTheme.dialogPadding;
          if (space < 120) return const SizedBox.shrink();
          final artworkWidth = min(space, min(330.0, size.maxHeight * .42));
          return Align(
            alignment: Alignment.bottomLeft,
            child: Container(
              foregroundDecoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [sky.withAlpha(0), sky],
                  stops: const [.68, 1],
                ),
              ),
              child: CapyLinkArtwork(width: artworkWidth),
            ),
          );
        }),
      ),
      dialog,
    ]);
  }
}

/// The description and the radio button share a single click target.
Widget capyLinkSessionChoice(
  BuildContext context, {
  required String label,
  required String value,
  required String groupValue,
  required ValueChanged<String?>? onChanged,
  String? description,
}) {
  final palette = CapyLinkMenu(context);
  final selected = value == groupValue;
  return MergeSemantics(
    child: InkWell(
      borderRadius: capyButtonCorners,
      mouseCursor: WidgetStateMouseCursor.clickable,
      onTap: onChanged == null ? null : () => onChanged(value),
      child: Padding(
        padding: capyOptionPadding.copyWith(top: 8, bottom: 8),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Radio<String>(
            value: value,
            groupValue: groupValue,
            activeColor: palette.accent,
            onChanged: onChanged,
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          const SizedBox(width: 8),
          Expanded(
              child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(translate(label),
                  style: TextStyle(
                    color:
                        onChanged == null ? palette.theme.disabledColor : null,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    height: 1.55,
                  )),
              if (description != null) ...[
                const SizedBox(height: 3),
                Text(translate(description),
                    style: palette.theme.textTheme.bodySmall?.copyWith(
                      fontSize: 13,
                      height: 1.5,
                      color: palette.dark
                          ? Colors.white60
                          : const Color(0xff677283),
                    )),
              ],
            ],
          )),
        ]),
      ),
    ),
  );
}

Widget capyLinkSessionTip(BuildContext context, String message) {
  final palette = CapyLinkMenu(context);
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    decoration: BoxDecoration(
        color: palette.highlight, borderRadius: capyButtonCorners),
    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Icon(Icons.info_outline_rounded, color: palette.accent, size: 18),
      const SizedBox(width: 8),
      Expanded(
          child: Text(translate(message),
              style: const TextStyle(fontSize: 13, height: 1.5))),
    ]),
  );
}
