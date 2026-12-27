import 'dart:async';
import 'dart:convert';

import 'package:bot_toast/bot_toast.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/shared_state.dart';
import 'package:flutter_hbb/common/widgets/setting_widgets.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/capylink_ui/menu.dart';
import 'package:flutter_hbb/desktop/capylink_ui/peer_dialog.dart';
import 'package:flutter_hbb/desktop/capylink_ui/session_dialog.dart';
import 'package:flutter_hbb/desktop/capylink_ui/settings.dart';
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:get/get.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:flutter_hbb/utils/http_service.dart' as http;

import '../../common.dart';
import '../../models/model.dart';
import '../../models/platform_model.dart';
import 'address_book.dart';

void clientClose(SessionID sessionId, FFI ffi) async {
  if (allowAskForNoteAtEndOfConnection(ffi, true)) {
    if (await showConnEndAuditDialogCloseCanceled(ffi: ffi)) {
      return;
    }
    closeConnection();
  } else {
    msgBox(sessionId, 'info', 'Close', 'Are you sure to close the connection?',
        '', ffi.dialogManager);
  }
}

abstract class ValidationRule {
  String get name;
  bool validate(String value);
}

class LengthRangeValidationRule extends ValidationRule {
  final int _min;
  final int _max;

  LengthRangeValidationRule(this._min, this._max);

  @override
  String get name => translate('length %min% to %max%')
      .replaceAll('%min%', _min.toString())
      .replaceAll('%max%', _max.toString());

  @override
  bool validate(String value) {
    return value.length >= _min && value.length <= _max;
  }
}

class RegexValidationRule extends ValidationRule {
  final String _name;
  final RegExp _regex;

  RegexValidationRule(this._name, this._regex);

  @override
  String get name => translate(_name);

  @override
  bool validate(String value) {
    return value.isNotEmpty ? value.contains(_regex) : false;
  }
}

void changeIdDialog() {
  var newId = "";
  var msg = "";
  var isInProgress = false;
  TextEditingController controller = TextEditingController();
  final RxString rxId = controller.text.trim().obs;

  final rules = [
    RegexValidationRule('starts with a letter', RegExp(r'^[a-zA-Z]')),
    LengthRangeValidationRule(6, 16),
    RegexValidationRule('allowed characters', RegExp(r'^[\w-]*$'))
  ];

  gFFI.dialogManager.show((setState, close, context) {
    submit() async {
      newId = controller.text.trim();

      final Iterable violations = rules.where((r) => !r.validate(newId));
      if (violations.isNotEmpty) {
        setState(() {
          msg = (isDesktop || isWebDesktop)
              ? '${translate('Prompt')}:  ${violations.map((r) => r.name).join(', ')}'
              : violations.map((r) => r.name).join(', ');
        });
        return;
      }

      setState(() {
        msg = "";
        isInProgress = true;
        bind.mainChangeId(newId: newId);
      });

      var status = await bind.mainGetAsyncStatus();
      while (status == " ") {
        await Future.delayed(const Duration(milliseconds: 100));
        status = await bind.mainGetAsyncStatus();
      }
      if (status.isEmpty) {
        // ok
        close();
        return;
      }
      setState(() {
        isInProgress = false;
        msg = (isDesktop || isWebDesktop)
            ? '${translate('Prompt')}: ${translate(status)}'
            : translate(status);
      });
    }

    return CustomAlertDialog(
      title: Text(translate("Change ID")),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(translate("id_change_tip")),
          const SizedBox(
            height: 12.0,
          ),
          if (isDesktop) capyLinkFieldLabel(context, translate('Your new ID')),
          TextField(
            decoration: InputDecoration(
                labelText: isDesktop ? null : translate('Your new ID'),
                errorText: msg.isEmpty ? null : translate(msg),
                suffixText: '${rxId.value.length}/16',
                suffixStyle: const TextStyle(fontSize: 12, color: Colors.grey)),
            inputFormatters: [
              LengthLimitingTextInputFormatter(16),
              // FilteringTextInputFormatter(RegExp(r"[a-zA-z][a-zA-z0-9\_]*"), allow: true)
            ],
            controller: controller,
            autofocus: true,
            onChanged: (value) {
              setState(() {
                rxId.value = value.trim();
                msg = '';
              });
            },
          ).workaroundFreezeLinuxMint(),
          const SizedBox(
            height: 8.0,
          ),
          (isDesktop || isWebDesktop)
              ? Obx(() => Wrap(
                    runSpacing: 8,
                    spacing: 4,
                    children: rules
                        .map((e) => capyLinkValidationRule(
                            context, e.name, e.validate(rxId.value)))
                        .toList(),
                  )).marginOnly(bottom: 8)
              : SizedBox.shrink(),
          // NOT use Offstage to wrap LinearProgressIndicator
          if (isInProgress) const LinearProgressIndicator(),
        ],
      ),
      actions: [
        dialogButton("Cancel", onPressed: close, isOutline: true),
        dialogButton("OK", onPressed: submit),
      ],
      onSubmit: submit,
      onCancel: close,
    );
  });
}

void changeWhiteList({Function()? callback}) async {
  final curWhiteList = await bind.mainGetOption(key: kOptionWhitelist);
  var newWhiteListField = curWhiteList == defaultOptionWhitelist
      ? ''
      : curWhiteList.split(',').join('\n');
  var controller = TextEditingController(text: newWhiteListField);
  var msg = "";
  var isInProgress = false;
  final isOptFixed = isOptionFixed(kOptionWhitelist);
  gFFI.dialogManager.show((setState, close, context) {
    return CustomAlertDialog(
      title: Text(translate("IP Whitelisting")),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(translate("whitelist_sep")),
          const SizedBox(
            height: 8.0,
          ),
          Text(translate("whitelist_cidr_tip")),
          const SizedBox(
            height: 8.0,
          ),
          Row(
            children: [
              Expanded(
                child: TextField(
                        minLines: isDesktop ? 4 : null,
                        maxLines: null,
                        decoration: InputDecoration(
                          errorText: msg.isEmpty ? null : translate(msg),
                        ),
                        controller: controller,
                        enabled: !isOptFixed,
                        autofocus: true)
                    .workaroundFreezeLinuxMint(),
              ),
            ],
          ),
          const SizedBox(
            height: 4.0,
          ),
          // NOT use Offstage to wrap LinearProgressIndicator
          if (isInProgress) const LinearProgressIndicator(),
        ],
      ),
      actions: [
        dialogButton("Cancel", onPressed: close, isOutline: true),
        if (!isOptFixed)
          dialogButton("Clear", onPressed: () async {
            await bind.mainSetOption(
                key: kOptionWhitelist, value: defaultOptionWhitelist);
            callback?.call();
            close();
          }, isOutline: true),
        if (!isOptFixed)
          dialogButton(
            "OK",
            onPressed: () async {
              setState(() {
                msg = "";
                isInProgress = true;
              });
              newWhiteListField = controller.text.trim();
              var newWhiteList = "";
              if (newWhiteListField.isEmpty) {
                // pass
              } else {
                final ips =
                    newWhiteListField.trim().split(RegExp(r"[\s,;\n]+"));
                // test ip
                final ipMatch = RegExp(
                    r"^(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9][0-9]?|0)\.(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9][0-9]?|0)\.(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9][0-9]?|0)\.(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9][0-9]?|0)(\/([1-9]|[1-2][0-9]|3[0-2])){0,1}$");
                final ipv6Match = RegExp(
                    r"^(((?:[0-9A-Fa-f]{1,4}))*((?::[0-9A-Fa-f]{1,4}))*::((?:[0-9A-Fa-f]{1,4}))*((?::[0-9A-Fa-f]{1,4}))*|((?:[0-9A-Fa-f]{1,4}))((?::[0-9A-Fa-f]{1,4})){7})(\/([1-9]|[1-9][0-9]|1[0-1][0-9]|12[0-8])){0,1}$");
                for (final ip in ips) {
                  if (!ipMatch.hasMatch(ip) && !ipv6Match.hasMatch(ip)) {
                    msg = "${translate("Invalid IP")} $ip";
                    setState(() {
                      isInProgress = false;
                    });
                    return;
                  }
                }
                newWhiteList = ips.join(',');
              }
              if (newWhiteList.trim().isEmpty) {
                newWhiteList = defaultOptionWhitelist;
              }
              await bind.mainSetOption(
                  key: kOptionWhitelist, value: newWhiteList);
              callback?.call();
              close();
            },
          ),
      ],
      onCancel: close,
    );
  });
}

void changeIdWhiteList({Function()? callback}) async {
  final curIdWhiteList = await bind.mainGetOption(key: kOptionIdWhitelist);
  var newIdWhiteListField = curIdWhiteList == defaultOptionWhitelist
      ? ''
      : curIdWhiteList.split(',').join('\n');
  var controller = TextEditingController(text: newIdWhiteListField);
  var msg = "";
  var isInProgress = false;
  final isOptFixed = isOptionFixed(kOptionIdWhitelist);
  gFFI.dialogManager.show((setState, close, context) {
    return CustomAlertDialog(
      title: Text(translate("ID whitelisting")),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(translate("whitelist_sep")),
          const SizedBox(
            height: 8.0,
          ),
          Text(translate("id_whitelist_wildcard_tip")),
          const SizedBox(
            height: 8.0,
          ),
          Text(translate("id_whitelist_caveat_tip")),
          const SizedBox(
            height: 8.0,
          ),
          Row(
            children: [
              Expanded(
                child: TextField(
                        minLines: isDesktop ? 4 : null,
                        maxLines: null,
                        decoration: InputDecoration(
                          errorText: msg.isEmpty ? null : translate(msg),
                        ),
                        controller: controller,
                        enabled: !isOptFixed,
                        autofocus: true)
                    .workaroundFreezeLinuxMint(),
              ),
            ],
          ),
          const SizedBox(
            height: 4.0,
          ),
          // NOT use Offstage to wrap LinearProgressIndicator
          if (isInProgress) const LinearProgressIndicator(),
        ],
      ),
      actions: [
        dialogButton("Cancel", onPressed: close, isOutline: true),
        if (!isOptFixed)
          dialogButton("Clear", onPressed: () async {
            await bind.mainSetOption(
                key: kOptionIdWhitelist, value: defaultOptionWhitelist);
            callback?.call();
            close();
          }, isOutline: true),
        if (!isOptFixed)
          dialogButton(
            "OK",
            onPressed: () async {
              setState(() {
                msg = "";
                isInProgress = true;
              });
              newIdWhiteListField = controller.text.trim();
              var newIdWhiteList = "";
              if (newIdWhiteListField.isEmpty) {
                // pass
              } else {
                final ids = newIdWhiteListField
                    .trim()
                    .split(RegExp(r"[\s,;\n]+"))
                    .where((e) => e.isNotEmpty)
                    .toList();
                // Separators are handled above; allow all other Unicode characters.
                for (final id in ids) {
                  final hasControlCharacters = id.runes.any(
                      (char) => char <= 0x1f || (char >= 0x7f && char <= 0x9f));
                  if (hasControlCharacters) {
                    msg = "${translate("Invalid ID")} $id";
                    setState(() {
                      isInProgress = false;
                    });
                    return;
                  }
                }
                newIdWhiteList = ids.join(',');
              }
              if (newIdWhiteList.trim().isEmpty) {
                newIdWhiteList = defaultOptionWhitelist;
              }
              await bind.mainSetOption(
                  key: kOptionIdWhitelist, value: newIdWhiteList);
              callback?.call();
              close();
            },
          ),
      ],
      onCancel: close,
    );
  });
}

Future<String> changeDirectAccessPort(
    String currentIP, String currentPort) async {
  final controller = TextEditingController(text: currentPort);
  await gFFI.dialogManager.show((setState, close, context) {
    return CustomAlertDialog(
      title: Text(translate("Change Local Port")),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 8.0),
          Row(
            children: [
              Expanded(
                child: TextField(
                        maxLines: null,
                        keyboardType: TextInputType.number,
                        decoration: InputDecoration(
                            hintText: '21118',
                            isCollapsed: true,
                            prefix: Text('$currentIP : '),
                            suffix: IconButton(
                                mouseCursor: SystemMouseCursors.click,
                                splashRadius: isDesktop ? 15 : null,
                                padding: EdgeInsets.zero,
                                icon: const Icon(Icons.clear, size: 16),
                                onPressed: () => controller.clear())),
                        inputFormatters: [
                          FilteringTextInputFormatter.allow(RegExp(
                              r'^([0-9]|[1-9]\d|[1-9]\d{2}|[1-9]\d{3}|[1-5]\d{4}|6[0-4]\d{3}|65[0-4]\d{2}|655[0-2]\d|6553[0-5])$')),
                        ],
                        controller: controller,
                        autofocus: true)
                    .workaroundFreezeLinuxMint(),
              ),
            ],
          ),
        ],
      ),
      actions: [
        dialogButton("Cancel", onPressed: close, isOutline: true),
        dialogButton("OK", onPressed: () async {
          await bind.mainSetOption(
              key: kOptionDirectAccessPort, value: controller.text);
          close();
        }),
      ],
      onCancel: close,
    );
  });
  return controller.text;
}

Future<String> changeAutoDisconnectTimeout(String old) async {
  final controller = TextEditingController(text: old);
  await gFFI.dialogManager.show((setState, close, context) {
    return CustomAlertDialog(
      title: Text(translate("Timeout in minutes")),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 8.0),
          Row(
            children: [
              Expanded(
                child: TextField(
                        maxLines: null,
                        keyboardType: TextInputType.number,
                        decoration: InputDecoration(
                            hintText: '10',
                            isCollapsed: true,
                            suffix: IconButton(
                                mouseCursor: SystemMouseCursors.click,
                                splashRadius: isDesktop ? 15 : null,
                                padding: EdgeInsets.zero,
                                icon: const Icon(Icons.clear, size: 16),
                                onPressed: () => controller.clear())),
                        inputFormatters: [
                          FilteringTextInputFormatter.allow(RegExp(
                              r'^([0-9]|[1-9]\d|[1-9]\d{2}|[1-9]\d{3}|[1-5]\d{4}|6[0-4]\d{3}|65[0-4]\d{2}|655[0-2]\d|6553[0-5])$')),
                        ],
                        controller: controller,
                        autofocus: true)
                    .workaroundFreezeLinuxMint(),
              ),
            ],
          ),
        ],
      ),
      actions: [
        dialogButton("Cancel", onPressed: close, isOutline: true),
        dialogButton("OK", onPressed: () async {
          await bind.mainSetOption(
              key: kOptionAutoDisconnectTimeout, value: controller.text);
          close();
        }),
      ],
      onCancel: close,
    );
  });
  return controller.text;
}

class DialogTextField extends StatelessWidget {
  final String title;
  final String? hintText;
  final bool obscureText;
  final String? errorText;
  final String? helperText;
  final Widget? prefixIcon;
  final Widget? suffixIcon;
  final TextEditingController controller;
  final FocusNode? focusNode;
  final TextInputType? keyboardType;
  final List<TextInputFormatter>? inputFormatters;
  final int? maxLength;

  static const kUsernameTitle = 'Username';
  static const kUsernameIcon = Icon(Icons.account_circle_outlined);
  static const kPasswordTitle = 'Password';
  static const kPasswordIcon = Icon(Icons.lock_outline);

  DialogTextField(
      {Key? key,
      this.focusNode,
      this.obscureText = false,
      this.errorText,
      this.helperText,
      this.prefixIcon,
      this.suffixIcon,
      this.hintText,
      this.keyboardType,
      this.inputFormatters,
      this.maxLength,
      required this.title,
      required this.controller})
      : super(key: key);

  @override
  Widget build(BuildContext context) {
    final error = errorText == null
        ? null
        : SelectableText(
            errorText!,
            style: TextStyle(
                color: Theme.of(context).colorScheme.error, fontSize: 12),
            textAlign: TextAlign.left,
          );
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (isDesktop && title.isNotEmpty)
                capyLinkFieldLabel(context, title),
              TextField(
                decoration: InputDecoration(
                  labelText: isDesktop ? null : title,
                  hintText: hintText,
                  prefixIcon: prefixIcon,
                  prefixIconConstraints:
                      isDesktop ? CapyLinkMenu.inputIconConstraints : null,
                  suffixIcon: suffixIcon,
                  suffixIconConstraints:
                      isDesktop ? CapyLinkMenu.inputIconConstraints : null,
                  helperText: helperText,
                  helperMaxLines: 8,
                  error: isDesktop ? error : null,
                ),
                controller: controller,
                focusNode: focusNode,
                autofocus: true,
                obscureText: obscureText,
                keyboardType: keyboardType,
                inputFormatters: inputFormatters,
                maxLength: maxLength,
              ),
              if (!isDesktop && error != null)
                Align(
                  alignment: Alignment.centerLeft,
                  child: error.paddingOnly(top: 8, left: 12),
                ),
            ],
          ).workaroundFreezeLinuxMint(),
        ),
      ],
    ).paddingSymmetric(vertical: 4.0);
  }
}

abstract class ValidationField extends StatelessWidget {
  ValidationField({Key? key}) : super(key: key);

  String? validate();
  bool get isReady;
}

class Dialog2FaField extends ValidationField {
  Dialog2FaField({
    Key? key,
    required this.controller,
    this.autoFocus = true,
    this.reRequestFocus = false,
    this.title,
    this.hintText,
    this.errorText,
    this.readyCallback,
    this.onChanged,
  }) : super(key: key);

  final TextEditingController controller;
  final bool autoFocus;
  final bool reRequestFocus;
  final String? title;
  final String? hintText;
  final String? errorText;
  final VoidCallback? readyCallback;
  final VoidCallback? onChanged;
  final errMsg = translate('2FA code must be 6 digits.');

  @override
  Widget build(BuildContext context) {
    return DialogVerificationCodeField(
      title: title ?? translate('2FA code'),
      controller: controller,
      errorText: errorText,
      autoFocus: autoFocus,
      reRequestFocus: reRequestFocus,
      hintText: hintText,
      readyCallback: readyCallback,
      onChanged: _onChanged,
      keyboardType: TextInputType.number,
      inputFormatters: [
        FilteringTextInputFormatter.allow(RegExp(r'[0-9]')),
      ],
    );
  }

  String get text => controller.text;
  bool get isAllDigits => text.codeUnits.every((e) => e >= 48 && e <= 57);

  @override
  bool get isReady => text.length == 6 && isAllDigits;

  @override
  String? validate() => isReady ? null : errMsg;

  _onChanged(StateSetter setState, SimpleWrapper<String?> errText) {
    onChanged?.call();

    if (text.length > 6) {
      setState(() => errText.value = errMsg);
      return;
    }

    if (!isAllDigits) {
      setState(() => errText.value = errMsg);
      return;
    }

    if (errText.value != null) {
      setState(() => errText.value = null);
    }
    if (isReady) readyCallback?.call();
  }
}

class DialogEmailCodeField extends ValidationField {
  DialogEmailCodeField({
    Key? key,
    required this.controller,
    this.autoFocus = true,
    this.reRequestFocus = false,
    this.hintText,
    this.errorText,
    this.readyCallback,
    this.onChanged,
  }) : super(key: key);

  final TextEditingController controller;
  final bool autoFocus;
  final bool reRequestFocus;
  final String? hintText;
  final String? errorText;
  final VoidCallback? readyCallback;
  final VoidCallback? onChanged;
  final errMsg = translate('Email verification code must be 6 characters.');

  @override
  Widget build(BuildContext context) {
    return DialogVerificationCodeField(
      title: translate('Verification code'),
      controller: controller,
      errorText: errorText,
      autoFocus: autoFocus,
      reRequestFocus: reRequestFocus,
      hintText: hintText,
      readyCallback: readyCallback,
      helperText: translate('verification_tip'),
      onChanged: _onChanged,
      keyboardType: TextInputType.visiblePassword,
    );
  }

  String get text => controller.text;

  @override
  bool get isReady => text.length == 6;

  @override
  String? validate() => isReady ? null : errMsg;

  _onChanged(StateSetter setState, SimpleWrapper<String?> errText) {
    onChanged?.call();

    if (text.length > 6) {
      setState(() => errText.value = errMsg);
      return;
    }

    if (isReady) {
      readyCallback?.call();
      return;
    }

    if (errText.value != null) {
      setState(() => errText.value = null);
    }
  }
}

class DialogVerificationCodeField extends StatefulWidget {
  DialogVerificationCodeField({
    Key? key,
    required this.controller,
    required this.title,
    this.autoFocus = true,
    this.reRequestFocus = false,
    this.helperText,
    this.hintText,
    this.errorText,
    this.textLength,
    this.readyCallback,
    this.onChanged,
    this.keyboardType,
    this.inputFormatters,
  }) : super(key: key);

  final TextEditingController controller;
  final bool autoFocus;
  final bool reRequestFocus;
  final String title;
  final String? helperText;
  final String? hintText;
  final String? errorText;
  final int? textLength;
  final VoidCallback? readyCallback;
  final Function(StateSetter setState, SimpleWrapper<String?> errText)?
      onChanged;
  final TextInputType? keyboardType;
  final List<TextInputFormatter>? inputFormatters;

  @override
  State<DialogVerificationCodeField> createState() =>
      _DialogVerificationCodeField();
}

class _DialogVerificationCodeField extends State<DialogVerificationCodeField> {
  final _focusNode = FocusNode();
  Timer? _timer;
  Timer? _timerReRequestFocus;
  SimpleWrapper<String?> errorText = SimpleWrapper(null);
  String _preText = '';

  @override
  void initState() {
    super.initState();
    if (widget.autoFocus) {
      _timer =
          Timer(Duration(milliseconds: 50), () => _focusNode.requestFocus());

      if (widget.onChanged != null) {
        widget.controller.addListener(() {
          final text = widget.controller.text.trim();
          if (text == _preText) return;
          widget.onChanged!(setState, errorText);
          _preText = text;
        });
      }
    }

    // software secure keyboard will take the focus since flutter 3.13
    // request focus again when android account password obtain focus
    if (isAndroid && widget.reRequestFocus) {
      _focusNode.addListener(() {
        if (_focusNode.hasFocus) {
          _timerReRequestFocus?.cancel();
          _timerReRequestFocus = Timer(
              Duration(milliseconds: 100), () => _focusNode.requestFocus());
        }
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _timerReRequestFocus?.cancel();
    _focusNode.unfocus();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return DialogTextField(
      title: widget.title,
      controller: widget.controller,
      errorText: widget.errorText ?? errorText.value,
      hintText: widget.hintText,
      focusNode: _focusNode,
      helperText: widget.helperText,
      keyboardType: widget.keyboardType,
      inputFormatters: widget.inputFormatters,
    );
  }
}

class PasswordWidget extends StatefulWidget {
  PasswordWidget({
    Key? key,
    required this.controller,
    this.autoFocus = true,
    this.reRequestFocus = false,
    this.hintText,
    this.errorText,
    this.title,
    this.maxLength,
  }) : super(key: key);

  final TextEditingController controller;
  final bool autoFocus;
  final bool reRequestFocus;
  final String? hintText;
  final String? errorText;
  final String? title;
  final int? maxLength;

  @override
  State<PasswordWidget> createState() => _PasswordWidgetState();
}

class _PasswordWidgetState extends State<PasswordWidget> {
  bool _passwordVisible = false;
  final _focusNode = FocusNode();
  Timer? _timer;
  Timer? _timerReRequestFocus;

  @override
  void initState() {
    super.initState();
    if (widget.autoFocus) {
      _timer =
          Timer(Duration(milliseconds: 50), () => _focusNode.requestFocus());
    }
    // software secure keyboard will take the focus since flutter 3.13
    // request focus again when android account password obtain focus
    if (isAndroid && widget.reRequestFocus) {
      _focusNode.addListener(() {
        if (_focusNode.hasFocus) {
          _timerReRequestFocus?.cancel();
          _timerReRequestFocus = Timer(
              Duration(milliseconds: 100), () => _focusNode.requestFocus());
        }
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _timerReRequestFocus?.cancel();
    _focusNode.unfocus();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return DialogTextField(
      title: translate(widget.title ?? DialogTextField.kPasswordTitle),
      hintText: translate(widget.hintText ?? 'Enter your password'),
      controller: widget.controller,
      prefixIcon: DialogTextField.kPasswordIcon,
      suffixIcon: IconButton(
        mouseCursor: SystemMouseCursors.click,
        iconSize: isDesktop ? 18 : null,
        splashRadius: isDesktop ? 15 : null,
        icon: Icon(
            // Based on passwordVisible state choose the icon
            _passwordVisible ? Icons.visibility : Icons.visibility_off,
            color: isDesktop ? null : MyTheme.lightTheme.primaryColor),
        onPressed: () {
          // Update the state i.e. toggle the state of passwordVisible variable
          setState(() {
            _passwordVisible = !_passwordVisible;
          });
        },
      ),
      obscureText: !_passwordVisible,
      errorText: widget.errorText,
      focusNode: _focusNode,
      maxLength: widget.maxLength,
    );
  }
}

void wrongPasswordDialog(SessionID sessionId,
    OverlayDialogManager dialogManager, type, title, text) {
  dialogManager.dismissAll();
  dialogManager.show((setState, close, context) {
    cancel() {
      close();
      closeConnection();
    }

    submit() {
      enterPasswordDialog(sessionId, dialogManager);
    }

    final actions = [
      dialogButton('Cancel', onPressed: cancel, isOutline: true),
      dialogButton('Retry', onPressed: submit),
    ];
    if (isDesktop) {
      return CapyLinkSessionDialog(
        manager: dialogManager,
        title: translate(title),
        icon: Icons.lock_outline_rounded,
        error: true,
        children: [Text(translate(text))],
        actions: actions,
        onSubmit: submit,
        onCancel: cancel,
      );
    }
    return CustomAlertDialog(
      content: msgboxContent(type, title, text),
      onSubmit: submit,
      onCancel: cancel,
      actions: actions,
    );
  });
}

void enterPasswordDialog(
    SessionID sessionId, OverlayDialogManager dialogManager) async {
  await _connectDialog(
    sessionId,
    dialogManager,
    passwordController: TextEditingController(),
  );
}

void enterUserLoginDialog(SessionID sessionId,
    OverlayDialogManager dialogManager, String osAccountDescTip,
    {bool waitForAccept = false}) async {
  await _connectDialog(
    sessionId,
    dialogManager,
    osUsernameController: TextEditingController(),
    osPasswordController: TextEditingController(),
    osAccountDescTip: osAccountDescTip,
    waitForAccept: waitForAccept,
  );
}

void enterUserLoginAndPasswordDialog(SessionID sessionId,
    OverlayDialogManager dialogManager, String osAccountDescTip) async {
  await _connectDialog(
    sessionId,
    dialogManager,
    osUsernameController: TextEditingController(),
    osPasswordController: TextEditingController(),
    passwordController: TextEditingController(),
    osAccountDescTip: osAccountDescTip,
  );
}

_connectDialog(
  SessionID sessionId,
  OverlayDialogManager dialogManager, {
  TextEditingController? osUsernameController,
  TextEditingController? osPasswordController,
  TextEditingController? passwordController,
  String? osAccountDescTip,
  bool waitForAccept = false,
}) async {
  final errUsername = ''.obs;
  final passwordError = ''.obs;
  var rememberPassword = false;
  if (passwordController != null) {
    rememberPassword =
        await bind.sessionGetRemember(sessionId: sessionId) ?? false;
    if (isDesktop) {
      passwordController.addListener(() {
        if (passwordError.isNotEmpty) passwordError.value = '';
      });
    }
  }
  if (osUsernameController != null) {
    osUsernameController.addListener(() {
      if (errUsername.value.isNotEmpty) {
        errUsername.value = '';
      }
    });
  }

  dialogManager.dismissAll();
  dialogManager.show((setState, close, context) {
    cancel() {
      close();
      closeConnection();
    }

    submit() {
      if (osUsernameController != null) {
        if (osUsernameController.text.trim().isEmpty) {
          errUsername.value = translate('Empty Username');
          return;
        }
      }
      final osUsername = osUsernameController?.text.trim() ?? '';
      final osPassword = osPasswordController?.text.trim() ?? '';
      final password = passwordController?.text.trim() ?? '';
      if (passwordController != null && password.isEmpty) {
        if (isDesktop) {
          passwordError.value = translate('Please enter your password');
        }
        return;
      }
      gFFI.login(
        osUsername,
        osPassword,
        sessionId,
        password,
        rememberPassword,
      );
      close();
      if (waitForAccept) {
        showWaitAcceptDialog(
            sessionId,
            'wait-remote-accept-nook',
            'Prompt',
            'Please wait for the remote side to accept your session request...',
            dialogManager);
      } else {
        dialogManager.showLoading(translate('Logging in...'),
            onCancel: closeConnection);
      }
    }

    final fields = <Widget>[
      if (osUsernameController != null && osPasswordController != null) ...[
        if (osAccountDescTip != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(translate(osAccountDescTip),
                maxLines: isDesktop ? null : 3,
                overflow: isDesktop ? null : TextOverflow.ellipsis,
                style: isDesktop ? null : const TextStyle(fontSize: 16)),
          ),
        Obx(() => DialogTextField(
              title: translate(DialogTextField.kUsernameTitle),
              controller: osUsernameController,
              prefixIcon: DialogTextField.kUsernameIcon,
              errorText: errUsername.isEmpty ? null : errUsername.value,
            )),
        if (isDesktop) const SizedBox(height: 6),
        PasswordWidget(
          controller: osPasswordController,
          title: isDesktop ? 'OS Password' : null,
          autoFocus: false,
        ),
        if (passwordController != null)
          isDesktop ? const Divider(height: 24) : const SizedBox(height: 12),
      ],
      if (passwordController != null) ...[
        if (!isDesktop)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(translate('verify_capylink_password_tip'),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 16)),
          ),
        Obx(() => PasswordWidget(
              title: isDesktop
                  ? '${translate(appName)} ${translate("Password")}'
                  : null,
              controller: passwordController,
              autoFocus: osUsernameController == null,
              errorText: passwordError.isEmpty ? null : passwordError.value,
            )),
        if (isDesktop) ...[
          const SizedBox(height: 6),
          CapyLinkSecurityOption(
            label: 'Remember password',
            icon: Icons.key_outlined,
            value: rememberPassword,
            onChanged: (value) => setState(() => rememberPassword = value),
          ),
        ] else
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            controlAffinity: ListTileControlAffinity.leading,
            title: Text(translate('Remember password')),
            value: rememberPassword,
            onChanged: (value) {
              if (value != null) setState(() => rememberPassword = value);
            },
          ),
      ],
    ];
    if (isDesktop) {
      return CapyLinkSessionDialog(
        manager: dialogManager,
        title: translate('Authentication Required'),
        icon: Icons.lock_outline_rounded,
        children: fields,
        actions: [
          dialogButton('Cancel', onPressed: cancel, isOutline: true),
          dialogButton('Connect', onPressed: submit),
        ],
        onSubmit: submit,
        onCancel: cancel,
      );
    }

    return CustomAlertDialog(
      title: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        Icon(Icons.password_rounded, color: MyTheme.accent),
        Text(translate('Password Required')).paddingOnly(left: 10),
      ]),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: fields,
      ),
      actions: [
        dialogButton(
          'Cancel',
          icon: Icon(Icons.close_rounded),
          onPressed: cancel,
          isOutline: true,
        ),
        dialogButton(
          'OK',
          icon: Icon(Icons.done_rounded),
          onPressed: submit,
        ),
      ],
      onSubmit: submit,
      onCancel: cancel,
    );
  });
}

void showWaitUacDialog(
    SessionID sessionId, OverlayDialogManager dialogManager, String type) {
  dialogManager.dismissAll();
  dialogManager.show(
      tag: '$sessionId-wait-uac',
      (setState, close, context) => isDesktop
          ? CapyLinkSessionDialog(
              manager: dialogManager,
              title: translate('Wait'),
              icon: Icons.hourglass_top_rounded,
              progress: true,
              children: [Text(translate('wait_accept_uac_tip'))],
              actions: [dialogButton('OK', onPressed: close)],
              onCancel: close,
            )
          : CustomAlertDialog(
              title: null,
              content: msgboxContent(type, 'Wait', 'wait_accept_uac_tip'),
              actions: [
                dialogButton(
                  'OK',
                  icon: Icon(Icons.done_rounded),
                  onPressed: close,
                ),
              ],
            ));
}

void showRequestElevationDialog(
    SessionID sessionId, OverlayDialogManager dialogManager) {
  RxString groupValue = ''.obs;
  RxString errUser = ''.obs;
  RxString errPwd = ''.obs;
  TextEditingController userController = TextEditingController();
  TextEditingController pwdController = TextEditingController();

  void onRadioChanged(String? value) {
    if (value != null) {
      groupValue.value = value;
    }
  }

  // TODO get from theme
  final double fontSizeNote = 13.00;

  late final Widget optionRequestPermissions = Obx(
    () => Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Radio(
          visualDensity: VisualDensity(horizontal: -4, vertical: -4),
          value: '',
          groupValue: groupValue.value,
          onChanged: onRadioChanged,
        ).marginOnly(right: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              InkWell(
                mouseCursor: SystemMouseCursors.click,
                hoverColor: Colors.transparent,
                onTap: () => groupValue.value = '',
                child: Text(
                  translate('Ask the remote user for authentication'),
                ),
              ).marginOnly(bottom: 10),
              Text(
                translate('Choose this if the remote account is administrator'),
                style: TextStyle(fontSize: fontSizeNote),
              ),
            ],
          ).marginOnly(top: 3),
        ),
      ],
    ),
  );

  late final Widget optionCredentials = Obx(
    () => Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Radio(
          visualDensity: VisualDensity(horizontal: -4, vertical: -4),
          value: 'logon',
          groupValue: groupValue.value,
          onChanged: onRadioChanged,
        ).marginOnly(right: 10),
        Expanded(
          child: InkWell(
            mouseCursor: SystemMouseCursors.click,
            hoverColor: Colors.transparent,
            onTap: () => onRadioChanged('logon'),
            child: Text(
              translate('Transmit the username and password of administrator'),
            ),
          ).marginOnly(top: 4),
        ),
      ],
    ),
  );

  late final Widget uacNote = Container(
    padding: EdgeInsets.fromLTRB(10, 8, 8, 8),
    decoration: BoxDecoration(
      color: MyTheme.currentThemeMode() == ThemeMode.dark
          ? Color.fromARGB(135, 87, 87, 90)
          : Colors.grey[100],
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: Colors.grey),
    ),
    child: Row(
      children: [
        Icon(Icons.info_outline_rounded, size: 20).marginOnly(right: 10),
        Expanded(
          child: Text(
            translate('still_click_uac_tip'),
            style: TextStyle(
                fontSize: fontSizeNote, fontWeight: FontWeight.normal),
          ),
        )
      ],
    ),
  );

  Widget credentials(BuildContext context) => Column(children: [
        if (isDesktop)
          capyLinkSessionTip(context, 'still_click_uac_tip')
        else
          uacNote,
        const SizedBox(height: 10),
        DialogTextField(
          controller: userController,
          title: translate('Username'),
          hintText: translate('elevation_username_tip'),
          prefixIcon: DialogTextField.kUsernameIcon,
          errorText: errUser.isEmpty ? null : errUser.value,
        ),
        PasswordWidget(
          controller: pwdController,
          autoFocus: false,
          errorText: errPwd.isEmpty ? null : errPwd.value,
        ),
      ]);

  dialogManager.dismissAll();
  dialogManager.show(tag: '$sessionId-request-elevation',
      (setState, close, context) {
    void submit() {
      if (groupValue.value == 'logon') {
        errUser.value = '';
        errPwd.value = '';
        if (userController.text.isEmpty) {
          errUser.value = translate('Empty Username');
          return;
        }
        if (pwdController.text.isEmpty) {
          errPwd.value = translate('Empty Password');
          return;
        }
        bind.sessionElevateWithLogon(
            sessionId: sessionId,
            username: userController.text,
            password: pwdController.text);
      } else {
        bind.sessionElevateDirect(sessionId: sessionId);
      }
      close();
      showWaitUacDialog(sessionId, dialogManager, "wait-uac");
    }

    if (isDesktop) {
      return CapyLinkSessionDialog(
        manager: dialogManager,
        title: translate('Request Elevation'),
        icon: Icons.admin_panel_settings_outlined,
        children: [
          Obx(() => Column(children: [
                capyLinkSessionChoice(
                  context,
                  label: 'Ask the remote user for authentication',
                  description:
                      'Choose this if the remote account is administrator',
                  value: '',
                  groupValue: groupValue.value,
                  onChanged: onRadioChanged,
                ),
                capyLinkSessionChoice(
                  context,
                  label: 'Transmit the username and password of administrator',
                  value: 'logon',
                  groupValue: groupValue.value,
                  onChanged: onRadioChanged,
                ),
                if (groupValue.value == 'logon') ...[
                  const SizedBox(height: 6),
                  credentials(context),
                ],
              ])),
        ],
        actions: [
          dialogButton('Cancel', onPressed: close, isOutline: true),
          dialogButton('Request Elevation', onPressed: submit),
        ],
        onSubmit: submit,
        onCancel: close,
      );
    }
    return CustomAlertDialog(
      title: Text(translate('Request Elevation')),
      content: Obx(() => Column(children: [
            optionRequestPermissions.marginOnly(bottom: 15),
            optionCredentials,
            Offstage(
              offstage: 'logon' != groupValue.value,
              child: credentials(context)
                  .marginOnly(left: stateGlobal.isPortrait.isFalse ? 35 : 0),
            ).marginOnly(top: 10),
          ])),
      actions: [
        dialogButton(
          'Cancel',
          icon: Icon(Icons.close_rounded),
          onPressed: close,
          isOutline: true,
        ),
        dialogButton(
          'OK',
          icon: Icon(Icons.done_rounded),
          onPressed: submit,
        )
      ],
      onSubmit: submit,
      onCancel: close,
    );
  });
}

void showOnBlockDialog(
  SessionID sessionId,
  String type,
  String title,
  String text,
  OverlayDialogManager dialogManager,
) {
  if (dialogManager.existing('$sessionId-wait-uac') ||
      dialogManager.existing('$sessionId-request-elevation')) {
    return;
  }
  dialogManager.show(tag: '$sessionId-$type', (setState, close, context) {
    void submit() {
      close();
      showRequestElevationDialog(sessionId, dialogManager);
    }

    final actions = [
      dialogButton('Wait', onPressed: close, isOutline: true),
      dialogButton('Request Elevation', onPressed: submit),
    ];
    if (isDesktop) {
      return CapyLinkSessionDialog(
        manager: dialogManager,
        title: translate(title),
        icon: Icons.admin_panel_settings_outlined,
        children: [
          createDialogContent(translate(text)),
          const SizedBox(height: 12),
          capyLinkSessionTip(context, 'request_elevation_tip'),
        ],
        actions: actions,
        onSubmit: submit,
        onCancel: close,
      );
    }
    return CustomAlertDialog(
      title: null,
      content: msgboxContent(type, title,
          "${translate(text)}${type.contains('uac') ? '\n' : '\n\n'}${translate('request_elevation_tip')}"),
      actions: actions,
      onSubmit: submit,
      onCancel: close,
    );
  });
}

void showElevationError(SessionID sessionId, String type, String title,
    String text, OverlayDialogManager dialogManager) {
  dialogManager.show(tag: '$sessionId-$type', (setState, close, context) {
    void submit() {
      close();
      showRequestElevationDialog(sessionId, dialogManager);
    }

    final canRetry = text != 'No permission';
    final actions = [
      dialogButton('Cancel', onPressed: close, isOutline: true),
      if (canRetry) dialogButton('Retry', onPressed: submit),
    ];
    if (isDesktop) {
      return CapyLinkSessionDialog(
        manager: dialogManager,
        title: translate(title),
        icon: Icons.gpp_bad_outlined,
        error: true,
        children: [createDialogContent(msgboxText(text))],
        actions: actions,
        onSubmit: canRetry ? submit : null,
        onCancel: close,
      );
    }
    return CustomAlertDialog(
      title: null,
      content: msgboxContent(type, title, text),
      actions: actions,
      onSubmit: submit,
      onCancel: close,
    );
  });
}

void showWaitAcceptDialog(SessionID sessionId, String type, String title,
    String text, OverlayDialogManager dialogManager) {
  dialogManager.dismissAll();
  dialogManager.show((setState, close, context) {
    onCancel() {
      closeConnection();
    }

    if (isDesktop) {
      return CapyLinkSessionDialog(
        manager: dialogManager,
        title: translate(title == 'Prompt' ? 'Request approval' : title),
        icon: Icons.hourglass_top_rounded,
        progress: true,
        children: [Text(translate(text))],
        actions: [
          dialogButton('Cancel', onPressed: onCancel, isOutline: true),
        ],
        onCancel: onCancel,
      );
    }
    return CustomAlertDialog(
      title: null,
      content: msgboxContent(type, title, text),
      actions: [
        dialogButton('Cancel', onPressed: onCancel, isOutline: true),
      ],
      onCancel: onCancel,
    );
  });
}

void showRestartRemoteDevice(PeerInfo pi, String id, SessionID sessionId,
    OverlayDialogManager dialogManager) async {
  final peer = [pi.username, pi.hostname].where((s) => s.isNotEmpty).join('@');
  final res =
      await dialogManager.show<bool>((setState, close, context) => isDesktop
          ? CapyLinkSessionDialog(
              manager: dialogManager,
              title: translate('Restart remote device'),
              icon: Icons.restart_alt_rounded,
              error: true,
              children: [
                Text(
                    '${translate('Are you sure you want to restart')} ${peer.isEmpty ? id.split('?').first : peer} ?'),
              ],
              actions: [
                dialogButton('Cancel', onPressed: close, isOutline: true),
                dialogButton('Restart remote device',
                    onPressed: () => close(true),
                    buttonStyle: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xffd54941))),
              ],
              onCancel: close,
              onSubmit: () => close(true),
            )
          : CustomAlertDialog(
              title: Row(children: [
                Icon(Icons.warning_rounded, color: Colors.redAccent, size: 28),
                Flexible(
                    child: Text(translate("Restart remote device"))
                        .paddingOnly(left: 10)),
              ]),
              content: Text(
                  "${translate('Are you sure you want to restart')} \n${pi.username}@${pi.hostname}($id) ?"),
              actions: [
                dialogButton(
                  "Cancel",
                  icon: Icon(Icons.close_rounded),
                  onPressed: close,
                  isOutline: true,
                ),
                dialogButton(
                  "OK",
                  icon: Icon(Icons.done_rounded),
                  onPressed: () => close(true),
                ),
              ],
              onCancel: close,
              onSubmit: () => close(true),
            ));
  if (res == true) bind.sessionRestartRemoteDevice(sessionId: sessionId);
}

showSetOSPassword(
  SessionID sessionId,
  bool login,
  OverlayDialogManager dialogManager,
  String? osPassword,
  Function()? closeCallback,
) async {
  final controller = TextEditingController();
  osPassword ??=
      await bind.sessionGetOption(sessionId: sessionId, arg: 'os-password') ??
          '';
  var autoLogin =
      await bind.sessionGetOption(sessionId: sessionId, arg: 'auto-login') !=
          '';
  controller.text = osPassword;
  dialogManager.show((setState, close, context) {
    closeWithCallback([dynamic]) {
      close();
      if (closeCallback != null) closeCallback();
    }

    submit() {
      var text = controller.text.trim();
      bind.sessionPeerOption(
          sessionId: sessionId, name: 'os-password', value: text);
      bind.sessionPeerOption(
          sessionId: sessionId,
          name: 'auto-login',
          value: autoLogin ? 'Y' : '');
      if (text != '' && login) {
        bind.sessionInputOsPassword(sessionId: sessionId, value: text);
      }
      closeWithCallback();
    }

    if (isDesktop) {
      return CapyLinkSessionDialog(
        manager: dialogManager,
        title: translate('OS Password'),
        icon: Icons.password_rounded,
        children: [
          PasswordWidget(controller: controller),
          const SizedBox(height: 6),
          CapyLinkSecurityOption(
            label: 'Auto Login',
            icon: Icons.login_rounded,
            value: autoLogin,
            onChanged: (value) => setState(() => autoLogin = value),
          ),
        ],
        actions: [
          dialogButton('Cancel', onPressed: closeWithCallback, isOutline: true),
          dialogButton(login ? 'OK' : 'Save', onPressed: submit),
        ],
        onSubmit: submit,
        onCancel: closeWithCallback,
      );
    }
    return CustomAlertDialog(
      title: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.password_rounded, color: MyTheme.accent),
          Text(translate('OS Password')).paddingOnly(left: 10),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          PasswordWidget(controller: controller),
          CheckboxListTile(
            contentPadding: const EdgeInsets.all(0),
            dense: true,
            controlAffinity: ListTileControlAffinity.leading,
            title: Text(
              translate('Auto Login'),
            ),
            value: autoLogin,
            onChanged: (v) {
              if (v == null) return;
              setState(() => autoLogin = v);
            },
          ),
        ],
      ),
      actions: [
        dialogButton(
          "Cancel",
          icon: Icon(Icons.close_rounded),
          onPressed: closeWithCallback,
          isOutline: true,
        ),
        dialogButton(
          "OK",
          icon: Icon(Icons.done_rounded),
          onPressed: submit,
        ),
      ],
      onSubmit: submit,
      onCancel: closeWithCallback,
    );
  });
}

Widget buildNoteTextField({
  required TextEditingController controller,
  required VoidCallback onEscape,
}) {
  final focusNode = FocusNode(
    onKey: (FocusNode node, RawKeyEvent evt) {
      if (evt.logicalKey.keyLabel == 'Enter') {
        if (evt is RawKeyDownEvent) {
          int pos = controller.selection.base.offset;
          controller.text =
              '${controller.text.substring(0, pos)}\n${controller.text.substring(pos)}';
          controller.selection =
              TextSelection.fromPosition(TextPosition(offset: pos + 1));
        }
        return KeyEventResult.handled;
      }
      if (evt.logicalKey.keyLabel == 'Esc') {
        if (evt is RawKeyDownEvent) {
          onEscape();
        }
        return KeyEventResult.handled;
      } else {
        return KeyEventResult.ignored;
      }
    },
  );

  return TextField(
    autofocus: true,
    keyboardType: TextInputType.multiline,
    textInputAction: TextInputAction.newline,
    decoration: InputDecoration(
      hintText: translate('input note here'),
      border: isDesktop
          ? null
          : OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
            ),
      contentPadding: EdgeInsets.all(12),
    ),
    minLines: 5,
    maxLines: null,
    maxLength: 256,
    controller: controller,
    focusNode: focusNode,
  ).workaroundFreezeLinuxMint();
}

showAuditDialog(FFI ffi) async {
  final controller = TextEditingController(
      text: bind.sessionGetLastAuditNote(sessionId: ffi.sessionId));
  ffi.dialogManager.show((setState, close, context) {
    submit() {
      var text = controller.text;
      bind.sessionSendNote(sessionId: ffi.sessionId, note: text);
      close();
    }

    final note = buildNoteTextField(controller: controller, onEscape: close);
    final actions = [
      dialogButton('Cancel', onPressed: close, isOutline: true),
      dialogButton(isDesktop ? 'Save' : 'OK', onPressed: submit),
    ];
    if (isDesktop) {
      return CapyLinkSessionDialog(
        manager: ffi.dialogManager,
        title: translate('Note'),
        icon: Icons.edit_note_rounded,
        children: [SizedBox(height: 132, child: note)],
        actions: actions,
        onSubmit: submit,
        onCancel: close,
      );
    }
    return CustomAlertDialog(
      title: Text(translate('Note')),
      content: SizedBox(width: 250, height: 120, child: note),
      actions: actions,
      onSubmit: submit,
      onCancel: close,
    );
  });
}

bool allowAskForNoteAtEndOfConnection(FFI? ffi, bool closedByControlling) {
  if (ffi == null) {
    return false;
  }
  return mainGetLocalBoolOptionSync(kOptionAllowAskForNoteAtEndOfConnection) &&
      bind
          .sessionGetAuditServerSync(sessionId: ffi.sessionId, typ: "conn")
          .isNotEmpty &&
      bind.sessionGetAuditGuid(sessionId: ffi.sessionId).isNotEmpty &&
      bind.sessionGetLastAuditNote(sessionId: ffi.sessionId).isEmpty &&
      (!closedByControlling ||
          bind.willSessionCloseCloseSession(sessionId: ffi.sessionId));
}

// return value: close canceled
//  true: return
//  false: go on
Future<bool> desktopTryShowTabAuditDialogCloseCancelled(
    {required String id, required DesktopTabController tabController}) async {
  try {
    final page =
        tabController.state.value.tabs.firstWhere((tab) => tab.key == id).page;
    final ffi = (page as dynamic).ffi;
    final res = await showConnEndAuditDialogCloseCanceled(ffi: ffi);
    return res;
  } catch (e) {
    debugPrint('Failed to show audit dialog: $e');
    return false;
  }
}

// return value:
//  true: return
//  false: go on
Future<bool> showConnEndAuditDialogCloseCanceled(
    {required FFI ffi, String? type, String? title, String? text}) async {
  final res = await _showConnEndAuditDialogCloseCanceled(
      ffi: ffi, type: type, title: title, text: text);
  if (res == true) {
    return true;
  }
  return false;
}

// return value:
//  true: return
//  false / null: go on
Future<bool?> _showConnEndAuditDialogCloseCanceled({
  required FFI ffi,
  String? type,
  String? title,
  String? text,
}) async {
  final closedByControlling = type == null;
  final showDialog = allowAskForNoteAtEndOfConnection(ffi, closedByControlling);
  if (!showDialog) {
    return false;
  }
  ffi.dialogManager.dismissAll();

  Future<void> updateAuditNoteByGuid(String auditGuid, String note) async {
    try {
      final apiServer = await bind.mainGetApiServer();
      if (apiServer.isEmpty) {
        debugPrint('API server is empty, cannot update audit note');
        return;
      }
      final url = '$apiServer/api/audit';
      var headers = getHttpHeaders();
      headers['Content-Type'] = "application/json";
      final body = jsonEncode({
        'guid': auditGuid,
        'note': note,
      });

      final response = await http.put(
        Uri.parse(url),
        headers: headers,
        body: body,
      );

      if (response.statusCode == 200) {
        debugPrint('Successfully updated audit note for GUID: $auditGuid');
      } else {
        debugPrint(
            'Failed to update audit note. Status: ${response.statusCode}, Body: ${response.body}');
      }
    } catch (e) {
      debugPrint('Error updating audit note: $e');
    }
  }

  final controller = TextEditingController();
  bool askForNote =
      mainGetLocalBoolOptionSync(kOptionAllowAskForNoteAtEndOfConnection);
  final isOptFixed = isOptionFixed(kOptionAllowAskForNoteAtEndOfConnection);
  bool isInProgress = false;

  return await ffi.dialogManager.show<bool>((setState, close, context) {
    cancel() {
      close(true);
    }

    set() async {
      if (isInProgress) return;
      setState(() {
        isInProgress = true;
      });
      var text = controller.text;
      if (text.isNotEmpty) {
        await updateAuditNoteByGuid(
                bind.sessionGetAuditGuid(sessionId: ffi.sessionId), text)
            .timeout(const Duration(seconds: 6), onTimeout: () {
          debugPrint('updateAuditNoteByGuid timeout after 6s');
        });
      }
      // Save the "ask for note" preference
      if (!isOptFixed) {
        await mainSetLocalBoolOption(
            kOptionAllowAskForNoteAtEndOfConnection, askForNote);
      }
    }

    submit() async {
      await set();
      close(false);
    }

    final relayHint = type == 'relay-hint' || type == 'relay-hint2';
    final buttons = [
      if (closedByControlling && isDesktop)
        dialogButton('Cancel',
            onPressed: isInProgress ? null : cancel, isOutline: true),
      dialogButton(closedByControlling && isDesktop ? 'Disconnect' : 'OK',
          isOutline: isDesktop && relayHint,
          onPressed: isInProgress ? null : submit)
    ];
    if (relayHint) {
      buttons.add(dialogButton('Retry',
          isOutline: isDesktop && type == 'relay-hint2',
          onPressed: isInProgress
              ? null
              : () async {
                  await set();
                  close(true);
                  ffi.ffiModel
                      .reconnect(ffi.dialogManager, ffi.sessionId, false);
                }));
      if (type == 'relay-hint2') {
        buttons.add(dialogButton('Connect via relay',
            onPressed: isInProgress
                ? null
                : () async {
                    await set();
                    close(true);
                    ffi.ffiModel
                        .reconnect(ffi.dialogManager, ffi.sessionId, true);
                  }));
      }
    }
    if (isDesktop) {
      return CapyLinkSessionDialog(
        manager: ffi.dialogManager,
        title: translate(
            closedByControlling ? 'Disconnect' : title ?? 'Disconnected'),
        icon: closedByControlling
            ? Icons.link_off_rounded
            : relayHint
                ? Icons.alt_route_rounded
                : Icons.info_outline_rounded,
        error: relayHint || type?.contains('error') == true,
        children: [
          createDialogContent(closedByControlling
              ? translate('Are you sure to close the connection?')
              : msgboxText(text ?? '')),
          const SizedBox(height: 16),
          capyLinkFieldLabel(context, translate('Note')),
          SizedBox(
            height: 146,
            child: buildNoteTextField(
              controller: controller,
              onEscape: () {
                if (!isInProgress) cancel();
              },
            ),
          ),
          if (!isOptFixed)
            CapyLinkSecurityOption(
              label: 'note-at-conn-end-tip',
              icon: Icons.edit_note_rounded,
              value: askForNote,
              onChanged: isInProgress
                  ? null
                  : (value) => setState(() => askForNote = value),
            ),
        ],
        progress: isInProgress,
        actions: buttons,
        onSubmit: isInProgress ? null : submit,
        onCancel: isInProgress ? null : cancel,
      );
    }
    if (closedByControlling) {
      buttons.add(dialogButton('Cancel',
          onPressed: isInProgress ? null : cancel, isOutline: true));
    }

    Widget content;
    if (closedByControlling) {
      content = SelectionArea(
          child: msgboxContent(
              'info', 'Close', 'Are you sure to close the connection?'));
    } else {
      content =
          SelectionArea(child: msgboxContent(type, title ?? '', text ?? ''));
    }

    return CustomAlertDialog(
      title: null,
      content: SizedBox(
          width: 350,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              content,
              const SizedBox(height: 16),
              SizedBox(
                height: 120,
                child: buildNoteTextField(
                  controller: controller,
                  onEscape: cancel,
                ),
              ),
              if (!isOptFixed) ...[
                const SizedBox(height: 8),
                InkWell(
                  mouseCursor: SystemMouseCursors.click,
                  onTap: () {
                    setState(() {
                      askForNote = !askForNote;
                    });
                  },
                  child: Row(
                    children: [
                      Checkbox(
                        value: askForNote,
                        onChanged: (value) {
                          setState(() {
                            askForNote = value ?? false;
                          });
                        },
                      ),
                      Expanded(
                        child: Text(
                          translate('note-at-conn-end-tip'),
                          style: const TextStyle(fontSize: 13),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              if (isInProgress)
                const LinearProgressIndicator().marginOnly(top: 4),
            ],
          )),
      actions: buttons,
      onSubmit: submit,
      onCancel: cancel,
    );
  });
}

void showConfirmSwitchSidesDialog(
    SessionID sessionId, String id, OverlayDialogManager dialogManager) async {
  dialogManager.show((setState, close, context) {
    submit() async {
      await bind.sessionSwitchSides(sessionId: sessionId);
      closeConnection(id: id);
    }

    if (isDesktop) {
      return CapyLinkSessionDialog(
        manager: dialogManager,
        title: translate('Switch Sides'),
        icon: Icons.swap_horiz_rounded,
        children: [
          Text(translate('Please confirm if you want to share your desktop?'))
        ],
        actions: [
          dialogButton('Cancel', onPressed: close, isOutline: true),
          dialogButton('Switch Sides', onPressed: submit),
        ],
        onSubmit: submit,
        onCancel: close,
      );
    }
    return CustomAlertDialog(
      content: msgboxContent('info', 'Switch Sides',
          'Please confirm if you want to share your desktop?'),
      actions: [
        dialogButton('Cancel', onPressed: close, isOutline: true),
        dialogButton('OK', onPressed: submit),
      ],
      onSubmit: submit,
      onCancel: close,
    );
  });
}

customImageQualityDialog(SessionID sessionId, String id, FFI ffi) async {
  double initQuality = kDefaultQuality;
  double initFps = kDefaultFps;
  bool qualitySet = false;
  bool fpsSet = false;

  bool? direct;
  try {
    direct = ConnectionTypeState.find(ffi.tabKey).direct.value ==
        ConnectionType.strDirect;
  } catch (_) {}
  bool hideFps = (await bind.mainIsUsingPublicServer() && direct != true) ||
      versionCmp(ffi.ffiModel.pi.version, '1.2.0') < 0;
  bool hideMoreQuality =
      (await bind.mainIsUsingPublicServer() && direct != true) ||
          versionCmp(ffi.ffiModel.pi.version, '1.2.2') < 0;

  setCustomValues({double? quality, double? fps}) async {
    if (quality != null) {
      qualitySet = true;
      await bind.sessionSetCustomImageQuality(
          sessionId: sessionId, value: quality.toInt());
    }
    if (fps != null) {
      fpsSet = true;
      await bind.sessionSetCustomFps(sessionId: sessionId, fps: fps.toInt());
    }
    if (!qualitySet) {
      qualitySet = true;
      await bind.sessionSetCustomImageQuality(
          sessionId: sessionId, value: initQuality.toInt());
    }
    if (!hideFps && !fpsSet) {
      fpsSet = true;
      await bind.sessionSetCustomFps(
          sessionId: sessionId, fps: initFps.toInt());
    }
  }

  final btnClose = dialogButton('Close', onPressed: () async {
    await setCustomValues();
    ffi.dialogManager.dismissAll();
  });

  // quality
  final quality = await bind.sessionGetCustomImageQuality(sessionId: sessionId);
  initQuality = quality != null && quality.isNotEmpty
      ? quality[0].toDouble()
      : kDefaultQuality;
  if (initQuality < kMinQuality ||
      initQuality > (!hideMoreQuality ? kMaxMoreQuality : kMaxQuality)) {
    initQuality = kDefaultQuality;
  }
  // fps
  final fpsOption =
      await bind.sessionGetOption(sessionId: sessionId, arg: 'custom-fps');
  initFps = fpsOption == null
      ? kDefaultFps
      : double.tryParse(fpsOption) ?? kDefaultFps;
  if (initFps < kMinFps || initFps > kMaxFps) {
    initFps = kDefaultFps;
  }

  final content = customImageQualityWidget(
      initQuality: initQuality,
      initFps: initFps,
      setQuality: (v) => setCustomValues(quality: v),
      setFps: (v) => setCustomValues(fps: v),
      showFps: !hideFps,
      showMoreQuality: !hideMoreQuality);
  if (isDesktop) {
    ffi.dialogManager.show((setState, close, context) => CapyLinkSessionDialog(
          manager: ffi.dialogManager,
          title: translate('Custom Image Quality'),
          icon: Icons.tune_rounded,
          children: [content],
          actions: [btnClose],
          onCancel: close,
        ));
    return;
  }
  msgBoxCommon(ffi.dialogManager, 'Custom Image Quality', content, [btnClose]);
}

int? _validateTrackpadSpeed(String text) {
  final speed = int.tryParse(text);
  if (speed == null || speed < kMinTrackpadSpeed || speed > kMaxTrackpadSpeed) {
    BotToast.showText(
      text:
          '${translate('Invalid format')}: $kMinTrackpadSpeed-$kMaxTrackpadSpeed',
      contentColor: Colors.red,
    );
    return null;
  }
  return speed;
}

Future<void> _saveTrackpadSpeed({
  required SessionID sessionId,
  required FFI ffi,
  required int initSpeed,
  required int speed,
}) async {
  if (speed == initSpeed) {
    return;
  }
  await bind.sessionSetTrackpadSpeed(sessionId: sessionId, value: speed);
  await ffi.inputModel.updateTrackpadSpeed();
}

void _showTrackpadSpeedSaveError(Object error, StackTrace stackTrace) {
  debugPrint('Failed to save trackpad speed: $error');
  debugPrintStack(stackTrace: stackTrace);
  BotToast.showText(
    text: translate('Failed'),
    contentColor: Colors.red,
  );
}

List<Widget> _trackpadSpeedDialogActions({
  required bool isSubmitting,
  required VoidCallback close,
  required VoidCallback submit,
}) {
  return [
    dialogButton(
      'Cancel',
      icon: isDesktop ? null : Icon(Icons.close_rounded),
      onPressed: isSubmitting ? null : close,
      isOutline: true,
    ),
    dialogButton(
      'OK',
      icon: isDesktop ? null : Icon(Icons.done_rounded),
      onPressed: isSubmitting ? null : submit,
    ),
  ];
}

void trackpadSpeedDialog(SessionID sessionId, FFI ffi) {
  final initSpeed = ffi.inputModel.trackpadSpeed;
  final curSpeed = SimpleWrapper(initSpeed);
  var speedText = initSpeed.toString();
  var isSubmitting = false;
  ffi.dialogManager.show((setState, close, context) {
    Future<void> submit([String? submittedText]) async {
      if (isSubmitting) {
        return;
      }
      speedText = submittedText ?? speedText;
      final speed = _validateTrackpadSpeed(speedText);
      if (speed == null) {
        return;
      }
      setState(() => isSubmitting = true);
      try {
        await _saveTrackpadSpeed(
          sessionId: sessionId,
          ffi: ffi,
          initSpeed: initSpeed,
          speed: speed,
        );
        close();
      } catch (error, stackTrace) {
        _showTrackpadSpeedSaveError(error, stackTrace);
        setState(() => isSubmitting = false);
      }
    }

    final speed = TrackpadSpeedWidget(
      value: curSpeed,
      onTextChanged: (text) => speedText = text,
      onTextSubmitted: submit,
    );
    final actions = _trackpadSpeedDialogActions(
      isSubmitting: isSubmitting,
      close: close,
      submit: submit,
    );
    if (isDesktop) {
      return CapyLinkSessionDialog(
        manager: ffi.dialogManager,
        title: translate('Trackpad speed'),
        icon: Icons.touch_app_outlined,
        children: [speed],
        actions: actions,
        onSubmit: isSubmitting ? null : submit,
        onCancel: isSubmitting ? null : close,
      );
    }
    return CustomAlertDialog(
      title: Text(
        translate('Trackpad speed'),
        style: TextStyle(fontSize: 21),
      ),
      content: speed,
      actions: actions,
      onSubmit: isSubmitting ? null : submit,
      onCancel: isSubmitting ? null : close,
    );
  });
}

void deleteConfirmDialog(Function onSubmit, String title) {
  gFFI.dialogManager.show((setState, close, context) {
    submit() async {
      await onSubmit();
      close();
    }

    return PeerDialog(
      title: isDesktop ? translate('Confirm Delete') : title,
      icon: Icons.delete_rounded,
      destructive: true,
      content: isDesktop ? Text(title) : const SizedBox.shrink(),
      onSubmit: submit,
      onCancel: close,
    );
  });
}

void editAbTagDialog(
    List<dynamic> currentTags, Function(List<dynamic>) onSubmit) {
  final tags = List.of(gFFI.abModel.currentAbTags);
  final selectedTag = List.of(currentTags).obs;

  gFFI.dialogManager.show((setState, close, context) {
    submit() async {
      await onSubmit(selectedTag);
      close();
    }

    return PeerDialog(
      title: translate('Edit Tag'),
      content: tags.isEmpty && isDesktop
          ? Text(translate('Untagged'))
          : AddressBookTagPicker(tags: tags, selected: selectedTag),
      onSubmit: submit,
      onCancel: close,
    );
  });
}

void editAbPeerNoteDialog(String id) {
  final currentNote = gFFI.abModel.getPeerNote(id);
  var controller = TextEditingController(text: currentNote);

  gFFI.dialogManager.show((setState, close, context) {
    submit() async {
      await gFFI.abModel.changeNote(id: id, note: controller.text);
      close();
    }

    return PeerDialog(
      title: translate('Edit note'),
      content: TextField(
        controller: controller,
        autofocus: true,
        maxLines: 3,
        minLines: isDesktop ? 3 : 1,
        maxLength: 300,
        decoration: InputDecoration(
          labelText: isDesktop ? null : translate('Note'),
          hintText: isDesktop ? translate('Note') : null,
        ),
      ).workaroundFreezeLinuxMint(),
      onSubmit: submit,
      onCancel: close,
    );
  });
}

void renameDialog(
    {required String oldName,
    FormFieldValidator<String>? validator,
    required FutureOr<void> Function(String) onSubmit,
    Function? onCancel}) async {
  var controller = TextEditingController(text: oldName);
  final formKey = GlobalKey<FormState>();
  gFFI.dialogManager.show((setState, close, context) {
    submit() async {
      String text = controller.text.trim();
      if (validator != null && formKey.currentState?.validate() == false) {
        return;
      }
      await onSubmit(text);
      if (context.mounted) close();
    }

    cancel() {
      onCancel?.call();
      close();
    }

    return PeerDialog(
      title: translate('Rename'),
      icon: Icons.edit_rounded,
      content: Form(
        key: formKey,
        child: TextFormField(
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(
            labelText: isDesktop ? null : translate('Name'),
            hintText: isDesktop ? translate('Name') : null,
          ),
          validator: validator,
        ).workaroundFreezeLinuxMint(),
      ),
      onSubmit: submit,
      onCancel: cancel,
    );
  });
}

void changeBot({Function()? callback}) async {
  if (bind.mainHasValidBotSync()) {
    await bind.mainSetOption(key: "bot", value: "");
    callback?.call();
    return;
  }
  String errorText = '';
  bool loading = false;
  final controller = TextEditingController();
  gFFI.dialogManager.show((setState, close, context) {
    onVerify() async {
      final token = controller.text.trim();
      if (token == "") return;
      loading = true;
      errorText = '';
      setState(() {});
      final error = await bind.mainVerifyBot(token: token);
      if (error == "") {
        callback?.call();
        close();
      } else {
        errorText = translate(error);
        loading = false;
        setState(() {});
      }
    }

    final codeField = TextField(
      autofocus: true,
      controller: controller,
      decoration: InputDecoration(
        hintText: translate('Token'),
      ),
    ).workaroundFreezeLinuxMint();

    return CustomAlertDialog(
      title: Text(translate("Telegram bot")),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SelectableText(translate("enable-bot-desc"),
                  style: TextStyle(fontSize: 12))
              .marginOnly(bottom: 12),
          Row(children: [Expanded(child: codeField)]),
          if (errorText != '')
            Text(errorText, style: TextStyle(color: Colors.red))
                .marginOnly(top: 12),
        ],
      ),
      actions: [
        dialogButton("Cancel", onPressed: close, isOutline: true),
        loading
            ? CircularProgressIndicator()
            : dialogButton("OK", onPressed: onVerify),
      ],
      onCancel: close,
    );
  });
}

void change2fa({Function()? callback}) async {
  if (bind.mainHasValid2FaSync()) {
    try {
      await bind.mainSetOption(key: "2fa", value: "");
      callback?.call();
    } catch (error) {
      showToast(error.toString());
    }
    return;
  }
  var new2fa = (await bind.mainGenerate2Fa());
  final secretRegex = RegExp(r'secret=([^&]+)');
  final secret = secretRegex.firstMatch(new2fa)?.group(1);
  String? errorText;
  final controller = TextEditingController();
  var open = true;
  await gFFI.dialogManager.show((setState, close, context) {
    onVerify() async {
      final code = controller.text.trim();
      if (await bind.mainVerify2Fa(code: code)) {
        callback?.call();
        if (open) close();
      } else if (open && code == controller.text.trim()) {
        setState(() => errorText = translate('wrong-2fa-code'));
      }
    }

    final codeField = Dialog2FaField(
      controller: controller,
      errorText: errorText,
      onChanged: () => setState(() => errorText = null),
      title: translate('Verification code'),
      readyCallback: onVerify,
    );

    getOnSubmit() => codeField.isReady ? onVerify : null;

    return CustomAlertDialog(
      title: Text(translate("enable-2fa-title")),
      contentBoxConstraints: BoxConstraints(maxWidth: isDesktop ? 420 : 500),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SelectableText(translate("enable-2fa-desc"),
                  style: TextStyle(fontSize: 12))
              .marginOnly(bottom: 12),
          Align(
              alignment: isDesktop ? Alignment.center : Alignment.centerLeft,
              child: SizedBox.square(
                  dimension: 160,
                  child: QrImageView(
                    backgroundColor: Colors.white,
                    data: new2fa,
                    version: QrVersions.auto,
                    gapless: false,
                  ))).marginOnly(bottom: 6),
          Align(
            alignment: isDesktop ? Alignment.center : Alignment.centerLeft,
            child: SelectableText(secret ?? '',
                style: const TextStyle(fontSize: 13, letterSpacing: 1)),
          ).marginOnly(bottom: 12),
          Row(children: [Expanded(child: codeField)]),
        ],
      ),
      actions: [
        dialogButton("Cancel", onPressed: close, isOutline: true),
        dialogButton("OK", onPressed: getOnSubmit()),
      ],
      onCancel: close,
    );
  });
  open = false;
}

void enter2FaDialog(SessionID sessionId, OverlayDialogManager dialogManager,
    {bool wrongCode = false}) async {
  final controller = TextEditingController();
  final RxBool submitReady = false.obs;
  final RxBool trustThisDevice = false.obs;

  dialogManager.dismissAll();
  dialogManager.show((setState, close, context) {
    cancel() {
      close();
      closeConnection();
    }

    submit() {
      if (!submitReady.value) return;
      gFFI.send2FA(sessionId, controller.text.trim(), trustThisDevice.value);
      close();
      dialogManager.showLoading(translate('Logging in...'),
          onCancel: closeConnection);
    }

    late Dialog2FaField codeField;

    codeField = Dialog2FaField(
      controller: controller,
      title: translate('Verification code'),
      hintText: isDesktop ? translate('2FA code must be 6 digits.') : null,
      errorText: isDesktop && wrongCode ? translate('wrong-2fa-code') : null,
      onChanged: () {
        if (isDesktop && wrongCode) setState(() => wrongCode = false);
        submitReady.value = codeField.isReady;
      },
    );

    if (isDesktop) {
      return CapyLinkSessionDialog(
        manager: dialogManager,
        title: translate('enter-2fa-title'),
        icon: Icons.verified_user_outlined,
        children: [
          codeField,
          if (bind.sessionGetEnableTrustedDevices(sessionId: sessionId)) ...[
            const SizedBox(height: 6),
            Obx(() => CapyLinkSecurityOption(
                  label: 'Trust this device',
                  icon: Icons.devices_outlined,
                  value: trustThisDevice.value,
                  onChanged: (value) => trustThisDevice.value = value,
                )),
          ],
        ],
        actions: [
          dialogButton('Cancel', onPressed: cancel, isOutline: true),
          Obx(() => dialogButton('Verify',
              onPressed: submitReady.isTrue ? submit : null)),
        ],
        onSubmit: submit,
        onCancel: cancel,
      );
    }

    final trustField = Obx(() => CheckboxListTile(
          contentPadding: const EdgeInsets.all(0),
          dense: true,
          controlAffinity: ListTileControlAffinity.leading,
          title: Text(translate("Trust this device")),
          value: trustThisDevice.value,
          onChanged: (value) {
            if (value == null) return;
            trustThisDevice.value = value;
          },
        ));

    return CustomAlertDialog(
        title: Text(translate('enter-2fa-title')),
        content: Column(
          children: [
            codeField,
            if (bind.sessionGetEnableTrustedDevices(sessionId: sessionId))
              trustField,
          ],
        ),
        actions: [
          dialogButton('Cancel',
              onPressed: cancel,
              isOutline: true,
              style: TextStyle(
                  color: Theme.of(context).textTheme.bodyMedium?.color)),
          Obx(() => dialogButton(
                'OK',
                onPressed: submitReady.isTrue ? submit : null,
              )),
        ],
        onSubmit: submit,
        onCancel: cancel);
  });
}

// This dialog should not be dismissed, otherwise it will be black screen, have not reproduced this.
void showWindowsSessionsDialog(
    String type,
    String title,
    String text,
    OverlayDialogManager dialogManager,
    SessionID sessionId,
    String peerId,
    String sessions) {
  List<dynamic> sessionsList = [];
  try {
    sessionsList = json.decode(sessions);
  } catch (e) {
    print(e);
  }
  List<String> sids = [];
  List<String> names = [];
  for (var session in sessionsList) {
    sids.add(session['sid']);
    names.add(session['name']);
  }
  String selectedUserValue = sids.first;
  dialogManager.dismissAll();
  dialogManager.show((setState, close, context) {
    submit() {
      bind.sessionSendSelectedSessionId(
          sessionId: sessionId, sid: selectedUserValue);
      close();
    }

    if (isDesktop) {
      return CapyLinkSessionDialog(
        manager: dialogManager,
        title: translate(title),
        icon: Icons.people_outline_rounded,
        children: [
          Text(translate(text)),
          const SizedBox(height: 12),
          SizedBox(
            height: 38,
            child: CapyLinkSettingsSelect(
              options: Map.fromIterables(sids, names),
              value: selectedUserValue,
              onChanged: (sid) => setState(() => selectedUserValue = sid),
            ),
          ),
        ],
        actions: [dialogButton('Connect', onPressed: submit)],
      );
    }
    return CustomAlertDialog(
      title: null,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          msgboxContent(type, title, text).marginOnly(bottom: 12),
          ComboBox(
              keys: sids,
              values: names,
              initialKey: selectedUserValue,
              onChanged: (value) {
                selectedUserValue = value;
              }),
        ],
      ),
      actions: [
        dialogButton('Connect', onPressed: submit, isOutline: false),
      ],
    );
  });
}

Future<void> addPeersToAb(List<Peer> peers) async {
  final model = gFFI.abModel;
  if (!model.hasAddressBook) return;
  final mapList = peers.map((peer) => peer.toJson()).toList();
  if (model.books.length > 1) {
    final source = model.current;
    var guid = model.currentGuid;
    // Keep the dialog and its dropdown on the same Navigator.
    final selected = await showDialog<String>(
      context: globalKey.currentContext!,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => PeerDialog(
          title: translate('Add to address book'),
          content: addressBookPicker(guid, (id) => setState(() => guid = id)),
          onSubmit: () => Navigator.pop(context, guid),
          onCancel: () => Navigator.pop(context),
        ),
      ),
    );
    if (selected == null ||
        source != model.current ||
        !model.books.containsKey(selected)) return;
    await model.selectBook(selected);
    if (model.currentGuid != selected) return;
  }
  final errMsg = await model.addPeersTo(mapList);
  if (errMsg == null) {
    showToast(translate('Successful'));
  } else {
    BotToast.showText(text: errMsg, contentColor: Colors.red);
  }
}

void CommonConfirmDialog(OverlayDialogManager dialogManager, String content,
    VoidCallback onConfirm) {
  dialogManager.show((setState, close, context) {
    submit() {
      close();
      onConfirm.call();
    }

    return CustomAlertDialog(
      content: Row(
        children: [
          Expanded(
            child: Text(content,
                style: const TextStyle(fontSize: 15),
                textAlign: TextAlign.start),
          ),
        ],
      ).marginOnly(bottom: 12),
      actions: [
        dialogButton(translate("Cancel"), onPressed: close, isOutline: true),
        dialogButton(translate("OK"), onPressed: submit),
      ],
      onSubmit: submit,
      onCancel: close,
    );
  });
}

void changeUnlockPinDialog(String oldPin, Function() callback) {
  final pinController = TextEditingController(text: oldPin);
  final confirmController = TextEditingController(text: oldPin);
  String? pinErrorText;
  String? confirmationErrorText;
  final maxLength = bind.mainMaxEncryptLen();
  gFFI.dialogManager.show((setState, close, context) {
    submit() async {
      pinErrorText = null;
      confirmationErrorText = null;
      final pin = pinController.text.trim();
      final confirm = confirmController.text.trim();
      if (pin != confirm) {
        setState(() {
          confirmationErrorText =
              translate('The confirmation is not identical.');
        });
        return;
      }
      final errorMsg = bind.mainSetUnlockPin(pin: pin);
      if (errorMsg != '') {
        setState(() {
          pinErrorText = translate(errorMsg);
        });
        return;
      }
      callback.call();
      close();
    }

    return CustomAlertDialog(
      title: Text(translate("Set PIN")),
      content: Column(
        children: [
          DialogTextField(
            title: 'PIN',
            controller: pinController,
            obscureText: true,
            errorText: pinErrorText,
            maxLength: maxLength,
          ),
          DialogTextField(
            title: translate('Confirmation'),
            controller: confirmController,
            obscureText: true,
            errorText: confirmationErrorText,
            maxLength: maxLength,
          )
        ],
      ).marginOnly(bottom: 12),
      actions: [
        dialogButton(translate("Cancel"), onPressed: close, isOutline: true),
        dialogButton(translate("OK"), onPressed: submit),
      ],
      onSubmit: submit,
      onCancel: close,
    );
  });
}

void checkUnlockPinDialog(String correctPin, Function() passCallback) {
  final controller = TextEditingController();
  String? errorText;
  gFFI.dialogManager.show((setState, close, context) {
    submit() async {
      final pin = controller.text.trim();
      if (correctPin != pin) {
        setState(() {
          errorText = translate('Wrong PIN');
        });
        return;
      }
      passCallback.call();
      close();
    }

    return CustomAlertDialog(
      title: isDesktop ? Text(translate('Unlock with PIN')) : null,
      contentBoxConstraints: BoxConstraints(maxWidth: isDesktop ? 340 : 500),
      content: Row(
        children: [
          Expanded(
              child: PasswordWidget(
            title: 'PIN',
            controller: controller,
            errorText: errorText,
            hintText: '',
          ))
        ],
      ).marginOnly(bottom: 12),
      actions: [
        dialogButton(translate("Cancel"), onPressed: close, isOutline: true),
        dialogButton(translate("OK"), onPressed: submit),
      ],
      onSubmit: submit,
      onCancel: close,
    );
  });
}

void confrimDeleteTrustedDevicesDialog(
    RxList<TrustedDevice> trustedDevices, RxList<Uint8List> selectedDevices) {
  CommonConfirmDialog(gFFI.dialogManager, '${translate('Confirm Delete')}?',
      () async {
    if (selectedDevices.isEmpty) return;
    try {
      if (selectedDevices.length == trustedDevices.length) {
        await bind.mainClearTrustedDevices();
        trustedDevices.clear();
        selectedDevices.clear();
      } else {
        final json = jsonEncode(selectedDevices.map((e) => e.toList()).toList());
        await bind.mainRemoveTrustedDevices(json: json);
        trustedDevices.removeWhere((element) {
          return selectedDevices.contains(element.recordId);
        });
        selectedDevices.clear();
      }
    } catch (error) {
      showToast(error.toString());
    }
  });
}

Future<void> renewTrustedDevice(
    TrustedDevice device,
    RxList<TrustedDevice> trustedDevices,
    RxList<Uint8List> selectedDevices) async {
  try {
    final json = jsonEncode([device.recordId.toList()]);
    await bind.mainRenewTrustedDevices(json: json);
    final result = await TrustedDevice.get();
    selectedDevices.clear();
    trustedDevices.assignAll(result);
  } catch (error) {
    showToast(error.toString());
  }
}

void manageTrustedDeviceDialog() async {
  late final RxList<TrustedDevice> trustedDevices;
  try {
    trustedDevices = (await TrustedDevice.get()).obs;
  } catch (error) {
    showToast(error.toString());
    return;
  }
  RxList<Uint8List> selectedDevices = RxList.empty();
  gFFI.dialogManager.show((setState, close, context) {
    return CustomAlertDialog(
      title: Text(translate("Manage trusted devices")),
      contentBoxConstraints: BoxConstraints(maxWidth: isDesktop ? 660 : 500),
      content: trustedDevicesTable(trustedDevices, selectedDevices),
      actions: [
        Obx(() => dialogButton(translate("Delete"),
                buttonStyle: isDesktop
                    ? ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xffd54941))
                    : null,
                onPressed: selectedDevices.isEmpty
                    ? null
                    : () {
                        confrimDeleteTrustedDevicesDialog(
                          trustedDevices,
                          selectedDevices,
                        );
                      },
                isOutline: false)
            .marginOnly(top: 12)),
        dialogButton(translate("Close"), onPressed: close, isOutline: true)
            .marginOnly(top: 12),
      ],
      onCancel: close,
    );
  });
}

Widget trustedDeviceExpiration({
  required bool enabled,
  required VoidCallback onChanged,
  bool showLabel = true,
}) {
  final period = bind.mainGetOptionSync(key: kOptionTrustedDeviceExpiration);
  final periods = {
    '1': '1',
    '7': '7',
    '30': '30',
    '90': '90',
    '0': translate('Forever')
  };
  final fixed = isOptionFixed(kOptionTrustedDeviceExpiration);
  return Wrap(
    spacing: 12,
    runSpacing: 8,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      if (showLabel) Text(translate('Trust duration (days)')),
      SizedBox(
        width: isDesktop || isWebDesktop ? 140 : 100,
        height: 36,
        child: CapyLinkSettingsSelect(
          options: periods,
          value: periods.containsKey(period) ? period : '90',
          onChanged: !enabled || fixed
              ? null
              : (value) async {
                  try {
                    await bind.mainSetOption(
                        key: kOptionTrustedDeviceExpiration, value: value);
                  } catch (error) {
                    showToast(error.toString());
                  }
                  onChanged();
                },
        ),
      ),
    ],
  );
}

class TrustedDevice {
  late final Uint8List recordId;
  late final int time;
  late final int expiresAt;
  late final String id;
  late final String name;
  late final String platform;

  TrustedDevice.fromJson(Map<String, dynamic> json) {
    final recordIdList = json['record_id'] as List<dynamic>;
    recordId = Uint8List.fromList(recordIdList.cast<int>());
    time = json['time'];
    expiresAt = json['expires_at'];
    id = json['id'];
    name = json['name'];
    platform = json['platform'];
  }

  String daysRemaining() {
    if (expiresAt == 0) return translate('Forever');
    final remaining = expiresAt - DateTime.now().millisecondsSinceEpoch;
    if (remaining < 0) {
      return '0';
    }
    return (remaining / (24 * 60 * 60 * 1000)).toStringAsFixed(0);
  }

  static Future<List<TrustedDevice>> get() async {
    final List<TrustedDevice> devices = List.empty(growable: true);
    final devicesJson = await bind.mainGetTrustedDevices();
    final result = json.decode(devicesJson) as Map<String, dynamic>;
    final devicesList = result['devices'] as List;
    for (final device in devicesList) {
      devices.add(TrustedDevice.fromJson(device));
    }
    devices.sort((a, b) => b.time.compareTo(a.time));
    return devices;
  }
}

Widget trustedDevicesTable(
    RxList<TrustedDevice> devices, RxList<Uint8List> selectedDevices) {
  RxBool selectAll = false.obs;
  setSelectAll() {
    if (selectedDevices.isNotEmpty &&
        selectedDevices.length == devices.length) {
      selectAll.value = true;
    } else {
      selectAll.value = false;
    }
  }

  devices.listen((_) {
    setSelectAll();
  });
  selectedDevices.listen((_) {
    setSelectAll();
  });
  return FittedBox(
    child: Obx(() => DataTable(
          columns: [
            DataColumn(
                label: Checkbox(
              value: selectAll.value,
              onChanged: (value) {
                if (value == true) {
                  selectedDevices.clear();
                  selectedDevices.addAll(devices.map((e) => e.recordId));
                } else {
                  selectedDevices.clear();
                }
              },
            )),
            DataColumn(label: Text(translate('Platform'))),
            DataColumn(label: Text(translate('ID'))),
            DataColumn(label: Text(translate('Username'))),
            DataColumn(label: Text(translate('Days remaining'))),
          ],
          rows: devices.map((device) {
            final selected = selectedDevices.contains(device.recordId);
            return DataRow(selected: isDesktop && selected, cells: [
              DataCell(Checkbox(
                value: selected,
                onChanged: (value) {
                  if (value == null) return;
                  if (value) {
                    selectedDevices.remove(device.recordId);
                    selectedDevices.add(device.recordId);
                  } else {
                    selectedDevices.remove(device.recordId);
                  }
                },
              )),
              DataCell(Text(device.platform)),
              DataCell(Text(device.id)),
              DataCell(Text(device.name)),
              DataCell(Row(mainAxisSize: MainAxisSize.min, children: [
                Text(device.daysRemaining()),
                if (device.expiresAt != 0)
                  IconButton(
                    mouseCursor: SystemMouseCursors.click,
                    iconSize: isDesktop ? 18 : null,
                    splashRadius: isDesktop ? 15 : null,
                    icon: Icon(Icons.refresh),
                    tooltip: translate('Renew trust'),
                    onPressed: () =>
                        renewTrustedDevice(device, devices, selectedDevices),
                  ),
              ])),
            ]);
          }).toList(),
        )),
  );
}
