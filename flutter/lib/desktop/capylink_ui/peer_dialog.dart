import 'dart:async';

import 'package:flutter/material.dart';

import '../../common.dart';
import 'main_window.dart';
import 'menu.dart';

/// Device actions keep the shared overlay, keyboard handling and mobile layout.
class PeerDialog extends StatefulWidget {
  final String title;
  final Widget content;
  final FutureOr<void> Function() onSubmit;
  final VoidCallback onCancel;
  final bool destructive;
  final IconData? icon;

  const PeerDialog({
    super.key,
    required this.title,
    required this.content,
    required this.onSubmit,
    required this.onCancel,
    this.destructive = false,
    this.icon,
  });

  @override
  State<PeerDialog> createState() => _PeerDialogState();
}

class _PeerDialogState extends State<PeerDialog> {
  bool busy = false;

  // Enter and the footer must not start the same operation twice.
  Future<void> run(FutureOr<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await action();
    } catch (error) {
      if (mounted) showToast('${translate('Failed')}\n$error');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final submit = busy ? null : () => run(widget.onSubmit);
    final cancel = busy ? null : widget.onCancel;
    if (!isDesktop) {
      return CustomAlertDialog(
        title: widget.icon == null
            ? Text(widget.title)
            : Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                Icon(widget.icon,
                    color: widget.destructive ? Colors.red : MyTheme.accent),
                const SizedBox(width: 10),
                Flexible(
                    child: Text(widget.title, overflow: TextOverflow.ellipsis)),
              ]),
        content: busy
            ? Column(mainAxisSize: MainAxisSize.min, children: [
                widget.content,
                const LinearProgressIndicator(),
              ])
            : widget.content,
        actions: [
          dialogButton('Cancel', onPressed: cancel, isOutline: true),
          dialogButton('OK', onPressed: submit),
        ],
        onSubmit: submit,
        onCancel: cancel,
      );
    }

    return CustomAlertDialog(
      titlePadding: capyLinkDialogTitlePadding,
      title: capyLinkDialogTitle(context, widget.title, cancel,
          destructive: widget.destructive),
      content: SizedBox(
          width: 400,
          child: IgnorePointer(ignoring: busy, child: widget.content)),
      actions: [
        OutlinedButton(
          onPressed: cancel,
          child: Text(translate('Cancel')),
        ),
        ElevatedButton(
          style: widget.destructive
              ? ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xffd54941))
              : null,
          onPressed: submit,
          child: busy
              ? const SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : Text(translate(widget.destructive ? 'Delete' : 'OK')),
        ),
      ],
      onSubmit: submit,
      onCancel: cancel,
    );
  }
}

const capyLinkDialogTitlePadding = EdgeInsets.fromLTRB(24, 18, 16, 0);

Widget capyLinkDialogTitle(
    BuildContext context, String title, VoidCallback? cancel,
    {bool destructive = false}) {
  final palette = CapyLinkMenu(context);
  return Row(children: [
    if (destructive) ...[
      Icon(Icons.error_rounded, size: 22, color: palette.danger),
      const SizedBox(width: 8),
    ],
    Expanded(child: Text(title)),
    IconButton(
      tooltip: translate('Close'),
      onPressed: cancel,
      icon: const Icon(Icons.close_rounded, size: 19),
      color: palette.dark ? Colors.white70 : Colors.black54,
      splashRadius: 16,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 32, height: 32),
    ),
  ]);
}

Widget capyLinkValidationRule(BuildContext context, String name, bool checked) {
  if (!isDesktop) {
    return Chip(
      label: Text(name,
          style: TextStyle(
            color: checked ? const Color(0xff0a9471) : const Color(0xffc6569d),
          )),
      backgroundColor:
          checked ? const Color(0xffd0f7ed) : const Color(0xfff7cde8),
    );
  }
  return Row(mainAxisSize: MainAxisSize.min, children: [
    Icon(checked ? Icons.check_circle_rounded : Icons.circle_outlined,
        size: 15,
        color: checked ? const Color(0xff00a870) : Theme.of(context).hintColor),
    const SizedBox(width: 5),
    Flexible(child: Text(name, style: const TextStyle(fontSize: 13))),
    const SizedBox(width: 9),
  ]);
}

Widget capyLinkFieldLabel(BuildContext context, String label) {
  return Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Text(label,
        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              fontSize: 14,
              fontWeight: FontWeight.w500,
            )),
  );
}

List<Widget>? capyLinkDialogActions(
    BuildContext context, List<Widget>? actions) {
  if (!isDesktop ||
      actions == null ||
      actions.length != 2 ||
      actions.first is! OutlinedButton ||
      actions.last is CircularProgressIndicator) {
    return actions;
  }
  return [
    // AlertDialog measures both intrinsic dimensions before laying out the footer.
    Row(children: [
      Expanded(
          child: SizedBox(
        width: 280,
        height: MediaQuery.textScalerOf(context)
            .scale(36)
            .clamp(36.0, double.infinity)
            .toDouble(),
        child: LayoutBuilder(builder: (context, constraints) {
          final compact = constraints.maxWidth <= 400;
          final fit = compact ? FlexFit.tight : FlexFit.loose;
          return Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            Flexible(fit: fit, child: actions.first),
            SizedBox(width: compact ? 12 : 8),
            Flexible(fit: fit, child: actions.last),
          ]);
        }),
      )),
    ]),
  ];
}

extension CapyLinkDialogStyle on AlertDialog {
  Widget withCapyLinkTheme(BuildContext context) {
    if (!isDesktop) return this;
    final palette = CapyLinkMenu(context);
    final base = palette.inputTheme;
    final dark = palette.dark;
    final foreground = dark ? Colors.white : Colors.black87;
    const shape = RoundedRectangleBorder(borderRadius: capyButtonCorners);
    const padding = EdgeInsets.symmetric(horizontal: 16);
    const size = Size(68, 34);
    final theme = base.copyWith(
      visualDensity: VisualDensity.standard,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: foreground,
          backgroundColor: dark ? Colors.white12 : const Color(0xfff0f1f3),
          side: BorderSide.none,
          shape: shape,
          padding: padding,
          minimumSize: size,
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: MyTheme.accent,
          foregroundColor: Colors.white,
          elevation: 0,
          shape: shape,
          padding: padding,
          minimumSize: size,
        ),
      ),
      dataTableTheme: base.dataTableTheme.copyWith(
        headingRowColor: WidgetStatePropertyAll(
            dark ? Colors.white10 : const Color(0xfff3f4f6)),
        headingRowHeight: 44,
        headingTextStyle:
            base.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
        dataRowColor: WidgetStateProperty.resolveWith((states) =>
            states.contains(WidgetState.selected) ? palette.highlight : null),
      ),
      dialogTheme: base.dialogTheme.copyWith(
        titleTextStyle: base.textTheme.titleMedium?.copyWith(
            color: foreground, fontSize: 18, fontWeight: FontWeight.w600),
        contentTextStyle: base.textTheme.bodyMedium
            ?.copyWith(color: foreground, fontSize: 14, height: 1.55),
        backgroundColor: palette.surface.color,
        elevation: 8,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(color: palette.border),
        ),
      ),
      textTheme: base.textTheme.copyWith(
        labelLarge: base.textTheme.labelLarge
            ?.copyWith(fontSize: 14, fontWeight: FontWeight.w500),
        titleMedium: base.textTheme.titleMedium
            ?.copyWith(fontSize: 14, fontWeight: FontWeight.w400),
        bodyMedium: base.textTheme.bodyMedium
            ?.copyWith(fontSize: 14, color: foreground, height: 1.5),
      ),
    );
    return Theme(data: theme, child: this);
  }
}
