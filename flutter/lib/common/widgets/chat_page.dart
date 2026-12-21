import 'package:dash_chat_2/dash_chat_2.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/models/chat_model.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';

import '../../desktop/capylink_ui/chat.dart';
import '../../desktop/capylink_ui/main_window.dart' show capyScrollGutter;
import '../../mobile/pages/home_page.dart';

enum ChatPageType {
  mobileMain,
  desktopCM,
}

class ChatPage extends StatelessWidget implements PageShape {
  late final ChatModel chatModel;
  final ChatPageType? type;

  ChatPage({ChatModel? chatModel, this.type}) {
    this.chatModel = chatModel ?? gFFI.chatModel;
  }

  @override
  final title = translate("Chat");

  @override
  final icon = unreadTopRightBuilder(gFFI.chatModel.mobileUnreadSum);

  @override
  final appBarActions = [
    PopupMenuButton<MessageKey>(
        tooltip: "",
        icon: unreadTopRightBuilder(gFFI.chatModel.mobileUnreadSum,
            icon: Icon(Icons.group)),
        itemBuilder: (context) {
          // only mobile need [appBarActions], just bind gFFI.chatModel
          final chatModel = gFFI.chatModel;
          return chatModel.messages.entries.map((entry) {
            final key = entry.key;
            final user = entry.value.chatUser;
            final client = gFFI.serverModel.clients
                .firstWhereOrNull((e) => e.id == key.connId);
            final connected =
                gFFI.serverModel.clients.any((e) => e.id == key.connId);
            return PopupMenuItem<MessageKey>(
              child: Row(
                children: [
                  Icon(
                          key.isOut
                              ? Icons.call_made_rounded
                              : Icons.call_received_rounded,
                          color: MyTheme.accent)
                      .marginOnly(right: 6),
                  Text("${user.firstName}   ${user.id}"),
                  if (connected)
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: Color.fromARGB(255, 46, 205, 139)),
                    ).marginSymmetric(horizontal: 2),
                  if (client != null)
                    unreadMessageCountBuilder(client.unreadChatMessageCount)
                        .marginOnly(left: 4)
                ],
              ),
              value: key,
            );
          }).toList();
        },
        onSelected: (key) {
          gFFI.chatModel.changeCurrentKey(key);
        })
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final panel = isDesktop && type != ChatPageType.mobileMain;
    final compact = panel && desktopType != DesktopType.main;
    final floating = panel && type != ChatPageType.desktopCM;
    final dark = theme.brightness == Brightness.dark;
    final receivedColor = !panel
        ? Colors.blueGrey
        : dark
            ? const Color(0xff293e56)
            : const Color(0xffeaf3ff);
    return ChangeNotifierProvider.value(
      value: chatModel,
      child: Container(
        color: floating
            ? (dark ? const Color(0xff18202d) : const Color(0xfff4f7fb))
            : theme.scaffoldBackgroundColor,
        child: Consumer<ChatModel>(
          builder: (context, chatModel, child) {
            bool isOwn(ChatMessage message) =>
                panel || type == ChatPageType.desktopCM
                    ? message.user.id == chatModel.me.id
                    : message.user.id.isBlank!;

            final readOnly = type == ChatPageType.mobileMain &&
                    (chatModel.currentKey.connId == ChatModel.clientModeID ||
                        gFFI.serverModel.clients.every((e) =>
                            e.id != chatModel.currentKey.connId ||
                            chatModel.currentUser == null)) ||
                type == ChatPageType.desktopCM &&
                    gFFI.serverModel.clients
                            .firstWhereOrNull(
                                (e) => e.id == chatModel.currentKey.connId)
                            ?.disconnected ==
                        true;
            return Stack(
              children: [
                LayoutBuilder(builder: (context, constraints) {
                  final messageWidth =
                      constraints.maxWidth * (compact ? .82 : .7);
                  final sideSpace = (constraints.maxWidth - messageWidth) / 2;
                  final chat = DashChat(
                    onSend: chatModel.send,
                    currentUser: chatModel.me,
                    messages: chatModel
                            .messages[chatModel.currentKey]?.chatMessages ??
                        [],
                    readOnly: readOnly,
                    messageListOptions: floating
                        ? floatingChatDates(theme)
                        : MessageListOptions(
                            dateSeparatorBuilder: panel
                                ? (time) =>
                                    DateUtils.isSameDay(time, DateTime.now())
                                        ? const SizedBox(height: 8)
                                        : DefaultDateSeparator(
                                            date: time,
                                            padding: const EdgeInsets.symmetric(
                                                vertical: 8),
                                          )
                                : null,
                          ),
                    inputOptions: InputOptions(
                      alwaysShowSend: panel,
                      inputMaxLines: compact ? 3 : 5,
                      inputToolbarStyle:
                          panel ? desktopChatComposer(theme) : null,
                      inputToolbarMargin: panel
                          ? EdgeInsets.fromLTRB(
                              compact ? 12 : 0, 12, compact ? 12 : 0, 4)
                          : const EdgeInsets.only(top: 8),
                      inputToolbarPadding: panel
                          ? const EdgeInsets.fromLTRB(16, 5, 5, 5)
                          : const EdgeInsets.all(8),
                      focusNode: chatModel.inputNode,
                      textController: chatModel.textController,
                      inputTextStyle: TextStyle(
                          fontSize: panel && !compact ? 15 : 14,
                          color: theme.textTheme.titleLarge?.color),
                      inputDecoration: panel
                          ? InputDecoration.collapsed(
                              hintText: translate('Write a message'))
                          : InputDecoration(
                              isDense: true,
                              hintText: translate('Write a message'),
                              filled: true,
                              fillColor: theme.colorScheme.background,
                              contentPadding: const EdgeInsets.all(10),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                      sendButtonBuilder: (send) {
                        final submit = chatModel.isConnManager
                            ? () => chatModel.checkSend(send)
                            : send;
                        if (panel) {
                          return DesktopSendButton(
                            controller: chatModel.textController,
                            onSend: submit,
                          );
                        }
                        return defaultSendButton(
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          color: MyTheme.accent,
                          icon: Icons.send_rounded,
                        )(submit);
                      },
                    ),
                    messageOptions: MessageOptions(
                      showOtherUsersAvatar: false,
                      showOtherUsersName: false,
                      textColor: Colors.white,
                      spaceWhenAvatarIsHidden:
                          panel ? sideSpace.clamp(0.0, capyScrollGutter) : 10,
                      maxWidth: messageWidth,
                      messagePadding: panel
                          ? EdgeInsets.symmetric(
                              horizontal: 12, vertical: floating ? 9 : 7)
                          : const EdgeInsets.all(11),
                      marginDifferentAuthor:
                          EdgeInsets.only(top: panel ? 10 : 15),
                      marginSameAuthor: EdgeInsets.only(top: panel ? 5 : 2),
                      messageTextBuilder: (message, _, __) {
                        final isOwnMessage = isOwn(message);
                        final textColor = panel && !isOwnMessage && !dark
                            ? const Color(0xff0a213e)
                            : Colors.white;
                        final time =
                            "${message.createdAt.hour}:${message.createdAt.minute.toString().padLeft(2, '0')}";
                        if (floating) {
                          return Tooltip(
                            message: time,
                            child: Text(message.text,
                                style: TextStyle(
                                    color: textColor,
                                    fontSize: 14,
                                    height: 1.4)),
                          );
                        }
                        return Column(
                          crossAxisAlignment: isOwnMessage
                              ? CrossAxisAlignment.end
                              : CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(message.text,
                                style: TextStyle(
                                    color: textColor,
                                    fontSize:
                                        panel ? (compact ? 14 : 15) : null)),
                            Text(
                              time,
                              style: TextStyle(
                                color: panel
                                    ? textColor
                                        .withAlpha(isOwnMessage ? 230 : 170)
                                    : textColor,
                                fontSize: panel ? 11 : 8,
                              ),
                            ).marginOnly(top: 3),
                          ],
                        );
                      },
                      messageDecorationBuilder:
                          (message, previousMessage, nextMessage) {
                        final isOwnMessage = isOwn(message);
                        if (floating) {
                          return floatingChatBubble(theme, isOwnMessage);
                        }
                        return defaultMessageDecoration(
                          color: isOwnMessage ? MyTheme.accent : receivedColor,
                          borderTopLeft: 8,
                          borderTopRight: 8,
                          borderBottomRight: isOwnMessage ? 2 : 8,
                          borderBottomLeft: isOwnMessage ? 8 : 2,
                        );
                      },
                    ),
                  ).workaroundFreezeLinuxMint();
                  return SelectionArea(child: chat);
                }),
              ],
            ).paddingOnly(bottom: 8);
          },
        ),
      ),
    );
  }
}
