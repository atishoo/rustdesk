import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/hbbs/hbbs.dart' show RequestException;
import 'package:flutter_hbb/common/widgets/dialog.dart';

import '../../common.dart';
import '../../models/ab_model.dart';
import '../../models/platform_model.dart';
import '../../models/user_model.dart';
import 'main_window.dart';
import 'menu.dart';
import 'peer_dialog.dart';
import 'settings.dart';

class CapyLinkAccount extends StatefulWidget {
  final String email;
  final String name;
  final Widget? avatar;
  final VoidCallback onLogin;
  final VoidCallback onLogout;

  const CapyLinkAccount({
    super.key,
    required this.email,
    required this.name,
    required this.avatar,
    required this.onLogin,
    required this.onLogout,
  });

  @override
  State<CapyLinkAccount> createState() => _CapyLinkAccountState();
}

class _CapyLinkAccountState extends State<CapyLinkAccount> {
  late Future<AccountOverview> overview = gFFI.userModel.loadAccountOverview();
  bool expanded = false;

  void refresh() {
    setState(() {
      overview = gFFI.userModel.loadAccountOverview();
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = CapyLinkMenu(context);
    final theme = palette.theme;
    final secondary = theme.textTheme.bodyMedium?.copyWith(
      fontSize: 14,
      color: palette.dark ? Colors.white70 : Colors.black54,
    );
    const shape = RoundedRectangleBorder(borderRadius: capyButtonCorners);
    if (widget.email.isEmpty) {
      return Align(
        alignment: const Alignment(0, -0.18),
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            CircleAvatar(
              radius: 40,
              backgroundColor: palette.highlight,
              child: Icon(Icons.person_outline_rounded,
                  size: 46, color: palette.accent),
            ),
            const SizedBox(height: 18),
            Text(translate('Not signed in'),
                style: theme.textTheme.titleLarge
                    ?.copyWith(fontSize: 22, fontWeight: FontWeight.w600)),
            if (!bind.isDisableAb()) ...[
              const SizedBox(height: 6),
              Text(
                  translate(
                      'Sign in to access your address book across devices.'),
                  style: secondary,
                  textAlign: TextAlign.center),
            ],
            const SizedBox(height: 24),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                minimumSize: const Size(160, 38),
                shape: shape,
                elevation: 0,
                backgroundColor: MyTheme.accent,
                foregroundColor: Colors.white,
              ),
              onPressed: widget.onLogin,
              child: Text(translate('Login')),
            ),
          ]),
        ),
      );
    }

    Widget identity(String text, TextStyle? style) => Tooltip(
          message: text,
          child: SelectionArea(
            child: Text(text,
                maxLines: 1, overflow: TextOverflow.ellipsis, style: style),
          ),
        );

    Widget metric(String label, int? count, IconData icon, Color color) {
      return Expanded(
          child: Row(children: [
        Container(
          width: 42,
          height: 42,
          decoration: BoxDecoration(
            color: color.withAlpha(palette.dark ? 42 : 21),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(icon, size: 22, color: color),
        ),
        const SizedBox(width: 12),
        Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(count?.toString() ?? '—',
              style: theme.textTheme.titleLarge
                  ?.copyWith(fontWeight: FontWeight.w600, fontSize: 24)),
          const SizedBox(height: 4),
          Text(translate(label), style: secondary),
        ])),
      ]));
    }

    final link = capyLinkStyle(palette.accent,
        padding: const EdgeInsetsDirectional.only(start: 10));
    return FutureBuilder<AccountOverview>(
      future: overview,
      builder: (context, snapshot) {
        final loading = snapshot.connectionState != ConnectionState.done;
        final account = loading ? null : snapshot.data;
        final info = account?.info;
        final hasPassword = info?['password_set'] as bool?;
        final logins = (info?['recent_logins'] as List? ?? const [])
            .whereType<Map<String, dynamic>>();
        final metrics = [
          if (!bind.isDisableGroupPanel())
            metric('My devices', info?['devices'],
                Icons.desktop_windows_outlined, palette.accent),
          if (!bind.isDisableAb()) ...[
            metric(
                'Address book entries',
                info?['entries'],
                Icons.import_contacts_rounded,
                palette.dark
                    ? const Color(0xff5cdbc2)
                    : const Color(0xff008c75)),
            metric(
                'Tags',
                info?['tags'],
                Icons.local_offer_outlined,
                palette.dark
                    ? const Color(0xffb8a6ff)
                    : const Color(0xff7054cf)),
          ],
        ];
        return ListView(children: [
          CapyLinkSettingsSection(
            title: translate('Profile'),
            action: OutlinedButton(
              style: OutlinedButton.styleFrom(
                backgroundColor: Colors.transparent,
                shape: shape,
                minimumSize: const Size(76, 32),
                visualDensity: VisualDensity.standard,
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                textStyle:
                    capyButtonTextStyle(context, fontWeight: FontWeight.w500),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                side: BorderSide(color: palette.danger),
                foregroundColor: palette.danger,
              ),
              onPressed: widget.onLogout,
              child: Text(translate('Logout')),
            ),
            children: [
              Row(children: [
                if (widget.avatar != null) widget.avatar!,
                const SizedBox(width: 16),
                Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Row(children: [
                        Flexible(
                            child: identity(
                                widget.name,
                                theme.textTheme.titleLarge?.copyWith(
                                    fontSize: 20,
                                    fontWeight: FontWeight.w600))),
                        const SizedBox(width: 6),
                        capyIconButton(
                            tooltip: translate('Edit nickname'),
                            icon: Icons.edit_outlined,
                            color: palette.accent,
                            onPressed: account == null
                                ? null
                                : () => edit(account, password: false)),
                      ]),
                      if (widget.name != widget.email) ...[
                        const SizedBox(height: 3),
                        identity(widget.email, secondary),
                      ],
                    ])),
              ]),
            ],
          ),
          if (metrics.isNotEmpty || snapshot.hasError || loading)
            CapyLinkSettingsSection(
              title: translate('Overview'),
              action: capyIconButton(
                tooltip: translate('Refresh'),
                onPressed: loading ? null : refresh,
                icon: Icons.refresh_rounded,
                color: secondary?.color,
              ),
              children: [
                if (loading) const LinearProgressIndicator(minHeight: 2),
                if (snapshot.hasError)
                  Row(children: [
                    Icon(Icons.error_outline, size: 18, color: palette.danger),
                    const SizedBox(width: 8),
                    Expanded(
                        child: Text(
                            translate(snapshot.error is RequestException
                                ? (snapshot.error as RequestException).cause
                                : 'network_error_tip'),
                            style: secondary)),
                    TextButton(
                        style: link,
                        onPressed: refresh,
                        child: Text(translate('Retry'))),
                  ])
                else if (metrics.isNotEmpty)
                  Padding(
                      padding: const EdgeInsets.only(top: 4, bottom: 6),
                      child: Row(children: [
                        for (final item in metrics) ...[
                          if (item != metrics.first)
                            SizedBox(
                                height: 40,
                                child: VerticalDivider(
                                    width: 40, color: palette.border)),
                          item,
                        ],
                      ])),
              ],
            ),
          if (!bind.isDisableAb())
            CapyLinkSettingsSection(
              title: translate('Address book'),
              children: [
                CapyLinkSecurityOption(
                  icon: Icons.sync_rounded,
                  label: 'Sync with recent sessions',
                  value: shouldSyncAb(),
                  onChanged: isOptionFixed(syncAbOption)
                      ? null
                      : (value) async {
                          await gFFI.abModel.setShouldAsync(value);
                          if (mounted) setState(() {});
                        },
                ),
              ],
            ),
          CapyLinkSettingsSection(
            title: translate('Security center'),
            children: [
              Row(children: [
                Icon(Icons.lock_outline_rounded,
                    size: 19, color: secondary?.color),
                const SizedBox(width: 10),
                Expanded(child: Text(translate('Account password'))),
                Text(
                    hasPassword == null
                        ? '—'
                        : translate(hasPassword ? 'Configured' : 'Not set'),
                    style: secondary),
                const SizedBox(width: 12),
                TextButton(
                    style: link,
                    onPressed: account == null
                        ? null
                        : () => edit(account, password: true),
                    child: Text(translate(hasPassword == false
                        ? 'Set Password'
                        : 'Change Password'))),
              ]),
              const SizedBox(height: 8),
              Row(children: [
                Icon(Icons.history_rounded, size: 20, color: secondary?.color),
                const SizedBox(width: 10),
                Expanded(child: Text(translate('Recent logins'))),
                if (logins.length > 1)
                  TextButton.icon(
                      style: link,
                      onPressed: () => setState(() => expanded = !expanded),
                      icon: Icon(
                          expanded
                              ? Icons.keyboard_arrow_up_rounded
                              : Icons.keyboard_arrow_down_rounded,
                          size: 18),
                      label:
                          Text(translate(expanded ? 'Collapse' : 'Show more'))),
              ]),
              if (logins.isEmpty)
                Align(
                    alignment: Alignment.centerLeft,
                    child: Padding(
                        padding: const EdgeInsets.only(left: 30, top: 4),
                        child: Text(
                            account == null
                                ? '—'
                                : translate('No login records'),
                            style: secondary)))
              else
                for (final login in logins.take(expanded ? logins.length : 1))
                  loginRow(login, secondary),
            ],
          ),
        ]);
      },
    );
  }

  Widget loginRow(Map<String, dynamic> login, TextStyle? style) {
    final date =
        DateTime.tryParse(login['created_at']?.toString() ?? '')?.toLocal();
    final platform = login['platform']?.toString().trim() ?? '';
    final client = switch (login['client']) {
      'webadmin' || 'webclient' => 'Web',
      'app' => translate(appName),
      _ => '—',
    };
    final details = [
      platform.isEmpty ? client : platform,
      if (login['ip_location'] case String location when location.isNotEmpty)
        location,
    ];
    return Padding(
        padding: const EdgeInsets.fromLTRB(30, 8, 0, 5),
        child: Row(children: [
          Expanded(child: Text(details.join('   ·   '), style: style)),
          Text(
              date == null || date.year <= 1
                  ? '—'
                  : date.toString().substring(0, 16),
              style: style),
        ]));
  }

  Future<void> edit(AccountOverview account, {required bool password}) async {
    final hasPassword = account.info['password_set'] == true;
    final currentName = gFFI.userModel.nickname.value;
    final value = TextEditingController(text: password ? '' : currentName);
    final old = password && hasPassword ? TextEditingController() : null;
    final confirm = password ? TextEditingController() : null;
    String? error;
    var saving = false;
    var active = true;

    await gFFI.dialogManager.show((setState, close, context) {
      void cancel() {
        if (!saving) close();
      }

      Future<void> save() async {
        if (saving || !active) return;
        if (!mounted) {
          close();
          return;
        }
        final name = value.text.trim();
        String? validation;
        if (!password) {
          if (name.isEmpty || name.runes.length > 32) {
            validation = 'Use 1–32 characters for your nickname.';
          }
        } else if (old != null && old.text.isEmpty) {
          validation = 'Please enter your password';
        } else if (value.text.runes.length < 4 ||
            value.text.runes.length > 32) {
          validation = 'Use 4–32 characters for your password.';
        } else if (confirm!.text != value.text) {
          validation = 'Passwords do not match';
        }
        if (validation != null) {
          setState(() => error = translate(validation!));
          return;
        }
        setState(() {
          saving = true;
          error = null;
        });
        try {
          await gFFI.userModel.updateAccount(account,
              newNickname: password ? null : name,
              oldPassword: old?.text,
              newPassword: password ? value.text : null);
          if (active) close();
        } catch (e) {
          if (!active) return;
          setState(() {
            saving = false;
            error = translate(
                e is RequestException ? e.cause : 'network_error_tip');
          });
        }
      }

      final title = password
          ? (hasPassword ? 'Change Password' : 'Set Password')
          : 'Edit nickname';
      return CustomAlertDialog(
        titlePadding: capyLinkDialogTitlePadding,
        title: capyLinkDialogTitle(
            context, translate(title), saving ? null : cancel),
        contentBoxConstraints: const BoxConstraints.tightFor(width: 380),
        content: AbsorbPointer(
            absorbing: saving,
            child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (!password)
                    DialogTextField(
                        controller: value,
                        title: translate('Nickname'),
                        hintText: error == null
                            ? translate(
                                'Use 1–32 characters for your nickname.')
                            : null,
                        errorText: error,
                        prefixIcon: const Icon(Icons.person_outline_rounded))
                  else ...[
                    if (old != null) ...[
                      PasswordWidget(
                          controller: old,
                          title: 'Current password',
                          hintText: 'Enter your password'),
                      const SizedBox(height: 6),
                    ],
                    PasswordWidget(
                        controller: value,
                        title: 'New password',
                        hintText: 'Use 4–32 characters for your password.',
                        autoFocus: !hasPassword),
                    const SizedBox(height: 6),
                    PasswordWidget(
                        controller: confirm!,
                        title: 'Confirm password',
                        hintText: 'Confirm password',
                        autoFocus: false),
                    const SizedBox(height: 12),
                    Text(translate('Saving signs you out on all devices.'),
                        style: Theme.of(context).textTheme.bodySmall),
                  ],
                  if (password && error != null)
                    Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(error!,
                            style: TextStyle(
                                color: CapyLinkMenu(context).danger,
                                fontSize: 13))),
                  if (saving) const LinearProgressIndicator(minHeight: 2),
                ])),
        onCancel: cancel,
        onSubmit: save,
        actions: [
          dialogButton('Cancel',
              onPressed: saving ? null : cancel, isOutline: true),
          dialogButton('Save', onPressed: saving ? null : save),
        ],
      );
    });
    active = false;
    value.dispose();
    old?.dispose();
    confirm?.dispose();
  }
}
