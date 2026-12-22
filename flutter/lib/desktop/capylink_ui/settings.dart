import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../models/platform_model.dart';
import '../../models/state_model.dart';
import '../widgets/update_progress.dart';
import 'detail_page.dart';
import 'main_window.dart';
import 'menu.dart';

class CapyLinkSettingsSection extends StatelessWidget {
  final String title;
  final List<Widget>? suffix;
  final Widget? action;
  final List<Widget> children;

  const CapyLinkSettingsSection({
    super.key,
    required this.title,
    this.suffix,
    this.action,
    this.children = const [],
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 18),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: theme.dividerColor)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (title.isNotEmpty)
          Row(children: [
            Expanded(
              child: Wrap(
                spacing: 14,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(title,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                      )),
                  ...?suffix,
                ],
              ),
            ),
            if (action != null) ...[
              const SizedBox(width: 12),
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 240),
                    child: action,
                  ),
                ),
              ),
            ],
          ]),
        if (title.isNotEmpty && children.isNotEmpty) const SizedBox(height: 10),
        for (final child in children)
          Padding(padding: const EdgeInsets.only(top: 4), child: child),
      ]),
    );
  }
}

class CapyLinkSecurityOption extends StatelessWidget {
  final String label;
  final EdgeInsetsGeometry? contentPadding;
  final IconData? icon;
  final Widget? trailing;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final bool warning;
  final String? description;
  final String? tooltip;

  const CapyLinkSecurityOption({
    super.key,
    required this.label,
    this.contentPadding,
    this.icon,
    this.trailing,
    required this.value,
    required this.onChanged,
    this.warning = false,
    this.description,
    this.tooltip,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final disabled = onChanged == null;
    final muted = theme.brightness == Brightness.dark
        ? Colors.white60
        : const Color(0xff677283);
    Widget title = Text(translate(label),
        style: theme.textTheme.bodyMedium
            ?.copyWith(color: disabled ? theme.disabledColor : null));
    if (tooltip != null) {
      title = Tooltip(
        message: tooltip!,
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Flexible(child: title),
          const SizedBox(width: 6),
          Icon(Icons.help_outline_rounded,
              size: 16, color: disabled ? theme.disabledColor : muted),
        ]),
      );
    }
    if (description != null) {
      title = Padding(
        padding: const EdgeInsets.symmetric(vertical: 9),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          title,
          const SizedBox(height: 5),
          Text(description!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: disabled ? theme.disabledColor : muted,
                fontSize: 13,
                height: 1.5,
              )),
        ]),
      );
    }
    // Descriptions already include vertical spacing. Leave room for wrapped labels.
    final padding = isDesktop && description == null
        ? capyOptionPadding.copyWith(top: 4, bottom: 4)
        : capyOptionPadding;
    return MergeSemantics(
      child: InkWell(
        borderRadius: capyButtonCorners,
        mouseCursor: WidgetStateMouseCursor.clickable,
        hoverColor: isDesktop ? CapyLinkMenu(context).highlight : null,
        onTap: disabled ? null : () => onChanged!(!value),
        child: Container(
          padding: contentPadding ?? padding,
          constraints: const BoxConstraints(minHeight: 38),
          child: Row(children: [
            if (!isDesktop)
              Checkbox(
                  value: value,
                  onChanged: disabled ? null : (_) => onChanged!(!value))
            else if (icon != null) ...[
              Icon(icon,
                  size: 19, color: disabled ? theme.disabledColor : muted),
              const SizedBox(width: 10),
            ],
            if (warning) ...[
              const Icon(Icons.warning_amber_rounded,
                  size: 18, color: Color(0xffed7b2f)),
              const SizedBox(width: 6),
            ],
            Expanded(
              child: trailing == null
                  ? title
                  : Row(children: [Flexible(child: title), trailing!]),
            ),
            if (isDesktop) ...[
              const SizedBox(width: 12),
              Align(
                widthFactor: .66,
                heightFactor: .66,
                child: CapyLinkSwitch(value: value, onChanged: onChanged),
              ),
            ],
          ]),
        ),
      ),
    );
  }
}

class CapyLinkSecurityNumber extends StatefulWidget {
  final String label;
  final String option;
  final String hint;
  final bool enabled;

  const CapyLinkSecurityNumber({
    super.key,
    required this.label,
    required this.option,
    required this.hint,
    required this.enabled,
  });

  @override
  State<CapyLinkSecurityNumber> createState() => _CapyLinkSecurityNumberState();
}

class _CapyLinkSecurityNumberState extends State<CapyLinkSecurityNumber> {
  late String saved = bind.mainGetOptionSync(key: widget.option);
  late String value = saved;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: capyOptionPadding
          .add(const EdgeInsetsDirectional.only(start: 29, bottom: 6)),
      child: Row(children: [
        Expanded(
            child: Text(translate(widget.label),
                style: TextStyle(
                    color: disabledTextColor(context, widget.enabled)))),
        SizedBox(
          width: 98,
          child: TextFormField(
            initialValue: saved,
            enabled: widget.enabled,
            style: Theme.of(context).textTheme.bodyMedium,
            onChanged: (input) => setState(() => value = input),
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp(
                  r'^([0-9]|[1-9]\d|[1-9]\d{2}|[1-9]\d{3}|[1-5]\d{4}|6[0-4]\d{3}|65[0-4]\d{2}|655[0-2]\d|6553[0-5])$')),
            ],
            decoration: InputDecoration(
              hintText: widget.hint,
              contentPadding:
                  const EdgeInsets.symmetric(vertical: 9, horizontal: 12),
            ),
          ).workaroundFreezeLinuxMint(),
        ),
        const SizedBox(width: 10),
        ElevatedButton(
          onPressed: !widget.enabled || value == saved
              ? null
              : () async {
                  final input = value;
                  await bind.mainSetOption(key: widget.option, value: input);
                  if (mounted) setState(() => saved = input);
                },
          child: Text(translate('Apply')),
        ),
      ]),
    );
  }
}

class CapyLinkSettingsSelect extends StatelessWidget {
  final Map<String, String> options;
  final String value;
  final ValueChanged<String>? onChanged;

  const CapyLinkSettingsSelect({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    if (!isDesktop) {
      return ComboBox(
        keys: options.keys.toList(),
        values: options.values.toList(),
        initialKey: value,
        enabled: onChanged != null,
        onChanged: (key) => onChanged?.call(key),
      );
    }
    final palette = CapyLinkMenu(context);
    final current = options.containsKey(value) ? value : options.keys.first;
    final textStyle = capyButtonTextStyle(context);
    const shape = RoundedRectangleBorder(borderRadius: capyButtonCorners);
    const padding = EdgeInsets.symmetric(horizontal: 10);

    return LayoutBuilder(builder: (context, constraints) {
      final width = constraints.maxWidth;
      final selectedKey = GlobalKey();

      Widget item(MapEntry<String, String> entry) {
        final selected = entry.key == current;
        return MenuItemButton(
          key: selected ? selectedKey : null,
          autofocus: selected,
          overflowAxis: Axis.vertical,
          trailingIcon: selected
              ? Icon(Icons.check_rounded, size: 17, color: palette.accent)
              : null,
          style: MenuItemButton.styleFrom(
            backgroundColor: selected ? palette.highlight : Colors.transparent,
            foregroundColor: selected ? palette.accent : textStyle?.color,
            overlayColor: palette.theme.colorScheme.onSurface,
            textStyle: textStyle,
            shape: shape,
            visualDensity: VisualDensity.standard,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            minimumSize: const Size(0, 34),
            padding: padding,
          ),
          onPressed: () {
            if (entry.key != value) onChanged?.call(entry.key);
          },
          child: Tooltip(
            message: entry.value,
            child:
                Text(entry.value, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
        );
      }

      final menu = MenuAnchor(
        crossAxisUnconstrained: false,
        onOpen: () => WidgetsBinding.instance.addPostFrameCallback((_) {
          final selected = selectedKey.currentContext;
          if (selected != null) {
            Scrollable.ensureVisible(selected, alignment: .5);
          }
        }),
        alignmentOffset: const Offset(0, 4),
        style: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(palette.surface.color),
          surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
          elevation: WidgetStatePropertyAll(palette.surface.elevation),
          shape: WidgetStatePropertyAll(palette.shape),
          padding: const WidgetStatePropertyAll(EdgeInsets.all(5)),
          minimumSize: WidgetStatePropertyAll(Size(width, 0)),
          maximumSize: WidgetStatePropertyAll(Size(width, 282)),
          visualDensity: VisualDensity.standard,
        ),
        menuChildren: options.entries.map(item).toList(),
        builder: (context, controller, _) {
          final open = controller.isOpen;
          return OutlinedButton(
            style: OutlinedButton.styleFrom(
              shape: shape,
              padding: padding,
              minimumSize: const Size(0, 36),
              visualDensity: VisualDensity.standard,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              foregroundColor: textStyle?.color,
              textStyle: textStyle,
              backgroundColor: palette.surface.color,
              disabledBackgroundColor: palette.border.withAlpha(95),
              overlayColor: Colors.transparent,
            ).copyWith(side: WidgetStateProperty.resolveWith((states) {
              if (states.contains(WidgetState.disabled)) {
                return BorderSide(color: palette.border);
              }
              final active = open ||
                  states.contains(WidgetState.focused) ||
                  states.contains(WidgetState.hovered);
              return BorderSide(
                  color: active ? palette.accent : palette.inputBorder);
            })),
            onPressed: onChanged == null
                ? null
                : open
                    ? controller.close
                    : controller.open,
            child: Row(children: [
              Expanded(
                  child: Text(options[current]!,
                      maxLines: 1, overflow: TextOverflow.ellipsis)),
              AnimatedRotation(
                turns: open ? .5 : 0,
                duration: const Duration(milliseconds: 150),
                child: Icon(Icons.expand_more_rounded,
                    size: 18,
                    color: open ? palette.accent : palette.theme.hintColor),
              ),
            ]),
          );
        },
      );
      return ScrollbarTheme(data: palette.compactScrollbar, child: menu);
    });
  }
}

class CapyLinkServiceSetting extends StatelessWidget {
  final bool stopped;
  final SvcStatus status;
  final VoidCallback? onPressed;

  const CapyLinkServiceSetting({
    super.key,
    required this.stopped,
    required this.status,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final (message, color) = stopped
        ? ('Service is not running', Colors.grey)
        : switch (status) {
            SvcStatus.ready => ('Ready', const Color(0xff0cbc48)),
            SvcStatus.connecting => ('connecting_status', Colors.orange),
            SvcStatus.notReady => ('not_ready_status', Colors.red),
          };
    return CapyLinkSettingsSection(
      title: translate('Service'),
      suffix: [
        Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.circle, size: 10, color: color),
          const SizedBox(width: 7),
          Flexible(child: Text(translate(message))),
        ]),
      ],
      action: ElevatedButton(
        style: ElevatedButton.styleFrom(minimumSize: const Size(94, 38)),
        onPressed: onPressed,
        child: Text(translate(stopped ? 'Start' : 'Stop')),
      ),
    );
  }
}

class LocalComputerUseSetting extends StatelessWidget {
  const LocalComputerUseSetting({super.key});

  static const _key = 'enable-local-computer-use';
  static final _enabled = RxnBool();
  static final _busy = false.obs;

  // Only explicit changes are saved. An unset enable-* option defaults to on.
  static Future<void> apply([bool? value]) async {
    if (_busy.value) return;
    _busy.value = true;
    try {
      final active = await kMacOSPermChannel.invokeMethod<bool>(
          'setLocalComputerUseEnabled',
          value ?? mainGetLocalBoolOptionSync(_key));
      _enabled.value = active;
      if (value != null && active == value) {
        await mainSetLocalBoolOption(_key, value);
      }
    } on PlatformException catch (error) {
      _enabled.value ??= false;
      if (value != null) showToast(error.message ?? error.code);
    } on MissingPluginException {
      _enabled.value = null;
    } finally {
      _busy.value = false;
    }
  }

  @override
  Widget build(BuildContext context) => Obx(() {
        final enabled = _enabled.value;
        if (enabled == null) return const SizedBox.shrink();
        return CapyLinkSettingsSection(
          title: translate('Local computer use'),
          action: CapyLinkSwitch(
            value: enabled,
            onChanged: _busy.value || isOptionFixed(_key) ? null : apply,
          ),
        );
      });
}

class CapyLinkThemeSetting extends StatelessWidget {
  final String value;
  final ValueChanged<String>? onChanged;

  const CapyLinkThemeSetting({
    super.key,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final accent = dark ? const Color(0xff75b8ff) : MyTheme.accent;
    Widget choice(String key, String label, IconData icon) {
      final selected = value == key;
      final color = onChanged == null
          ? theme.disabledColor
          : selected
              ? accent
              : theme.textTheme.bodyMedium?.color;
      return Expanded(
        child: Semantics(
          checked: selected,
          inMutuallyExclusiveGroup: true,
          enabled: onChanged != null,
          child: Material(
            color: selected
                ? accent.withAlpha(dark ? 32 : 18)
                : Colors.transparent,
            shape: RoundedRectangleBorder(
              borderRadius: capyButtonCorners,
              side: BorderSide(color: selected ? accent : theme.dividerColor),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              mouseCursor: WidgetStateMouseCursor.clickable,
              onTap: onChanged == null ? null : () => onChanged!(key),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Icon(icon, size: 23, color: color),
                            Icon(
                                selected
                                    ? Icons.check_circle
                                    : Icons.circle_outlined,
                                size: 18,
                                color: selected ? color : theme.disabledColor),
                          ]),
                      const SizedBox(height: 12),
                      Text(translate(label),
                          style: TextStyle(
                              color: color,
                              fontSize: 15,
                              fontWeight: FontWeight.w500)),
                    ]),
              ),
            ),
          ),
        ),
      );
    }

    return CapyLinkSettingsSection(title: translate('Theme'), children: [
      IntrinsicHeight(
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          choice('light', 'Light', Icons.light_mode_outlined),
          const SizedBox(width: 12),
          choice('dark', 'Dark', Icons.dark_mode_outlined),
          const SizedBox(width: 12),
          choice('system', 'Follow System', Icons.desktop_windows_outlined),
        ]),
      ),
    ]);
  }
}

class CapyLinkAbout extends StatelessWidget {
  final Map<String, String> details;
  final List<Widget> links;
  final String notice;

  const CapyLinkAbout({
    super.key,
    required this.details,
    required this.links,
    required this.notice,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final secondary = theme.textTheme.bodyMedium?.copyWith(
      color:
          theme.brightness == Brightness.dark ? Colors.white60 : Colors.black54,
      height: 1.6,
    );
    return SelectionArea(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 24),
          child: Row(children: [
            if (!isCustomClient) ...[
              Image.asset('assets/capylink-icon.png', width: 68, height: 68),
              const SizedBox(width: 16),
            ],
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text(isCustomClient ? appName : translate(appName),
                      style: theme.textTheme.titleLarge?.copyWith(
                          fontSize: 22, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 4),
                  Text(translate('Slogan_tip'), style: secondary),
                ])),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 180),
              child: const UpdateNotice(dismissible: false),
            ),
          ]),
        ),
        const Divider(height: 1),
        for (final entry in details.entries) ...[
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(
                  width: 148,
                  child: Text(translate(entry.key), style: secondary)),
              Expanded(
                  child: Text(entry.value,
                      style:
                          theme.textTheme.bodyMedium?.copyWith(height: 1.6))),
            ]),
          ),
          const Divider(height: 1),
        ],
        const SizedBox(height: 12),
        Wrap(spacing: 22, children: links),
        const SizedBox(height: 14),
        Text(notice, style: secondary),
        const SizedBox(height: 24),
      ]),
    );
  }
}
