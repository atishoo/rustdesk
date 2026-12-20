import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart' show isDesktop;
import 'package:flutter_hbb/models/platform_model.dart';

String _resolveApiServer({required String api, required String custom}) {
  final key = 'resolve-api-server:${jsonEncode([api, custom])}';
  final response = jsonDecode(bind.mainGetCommonSync(key: key));
  if (response['error'] != null) {
    throw FormatException('Failed to resolve API server: ${response['error']}');
  }
  return response['url'] as String;
}

bool shouldWarnApiServer(String? apiServer) {
  final uri = Uri.tryParse(apiServer?.trim() ?? '');
  if (uri == null || uri.host.isEmpty || uri.scheme != 'http') {
    return false;
  }
  return !const {'localhost', '127.0.0.1', '::1'}.contains(uri.host);
}

class ApiServerWarning extends StatelessWidget {
  final TextEditingController controller;
  final TextEditingController idController;
  final String message;
  final String emptyMessage;
  final String Function({required String api, required String custom})
      resolveApiServer;

  const ApiServerWarning({
    super.key,
    required this.controller,
    required this.idController,
    required this.message,
    required this.emptyMessage,
    this.resolveApiServer = _resolveApiServer,
  });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([controller, idController]),
      builder: (context, child) {
        final apiServer = controller.text;
        final idServer = idController.text;
        final String effectiveApiServer;
        try {
          effectiveApiServer =
              resolveApiServer(api: apiServer.trim(), custom: idServer.trim());
        } catch (error, stack) {
          FlutterError.reportError(FlutterErrorDetails(
            exception: error,
            stack: stack,
            context: ErrorDescription('while resolving the API server warning'),
          ));
          return const SizedBox.shrink();
        }
        if (!shouldWarnApiServer(effectiveApiServer)) {
          return const SizedBox.shrink();
        }
        final text = controller.text.trim().isEmpty ? emptyMessage : message;
        if (!isDesktop) {
          return Align(
            alignment: AlignmentDirectional.centerStart,
            child: Text(text, style: TextStyle(color: Colors.orange.shade700)),
          );
        }
        final dark = Theme.of(context).brightness == Brightness.dark;
        return Container(
          margin: const EdgeInsets.only(top: 6),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: dark ? const Color(0x27ed7b2f) : const Color(0xfffff1e9),
            borderRadius: BorderRadius.circular(4),
          ),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Icon(Icons.info_rounded, size: 17, color: Color(0xffed7b2f)),
            const SizedBox(width: 7),
            Expanded(
                child: Text(text,
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.4,
                      color: dark
                          ? const Color(0xffffba84)
                          : const Color(0xff984b16),
                    ))),
          ]),
        );
      },
    );
  }
}
