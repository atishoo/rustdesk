import 'dart:async';

import 'package:dash_chat_2/dash_chat_2.dart';
import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:draggable_float_widget/draggable_float_widget.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/shared_state.dart';
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/mobile/pages/home_page.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:get/get.dart';
import 'package:uuid/uuid.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../common.dart';
import '../common/widgets/overlay.dart';
import '../consts.dart' show kDesktopRemoteTabBarHeight;
import '../desktop/pages/server_page.dart' show checkClickTime;
import 'model.dart';

class MessageKey {
  final String peerId;
  final int connId;
  bool get isOut => connId == ChatModel.clientModeID;

  MessageKey(this.peerId, this.connId);

  @override
  bool operator ==(other) {
    return other is MessageKey &&
        other.peerId == peerId &&
        other.isOut == isOut &&
        (!isDesktop || other.connId == connId);
  }

  @override
  int get hashCode => Object.hash(peerId, isDesktop ? connId : isOut);
}

class MessageBody {
  ChatUser chatUser;
  List<ChatMessage> chatMessages;
  MessageBody(this.chatUser, this.chatMessages);

  void insert(ChatMessage cm) {
    chatMessages.insert(0, cm);
  }

  void clear() {
    chatMessages.clear();
  }
}

class ChatModel with ChangeNotifier {
  static final clientModeID = -1;

  OverlayEntry? chatIconOverlayEntry;
  OverlayEntry? chatWindowOverlayEntry;

  bool isConnManager = false;

  RxBool isWindowFocus = true.obs;
  BlockableOverlayState _blockableOverlayState = BlockableOverlayState();
  final Rx<VoiceCallStatus> _voiceCallStatus = Rx(VoiceCallStatus.notStarted);
  final RxBool _softKeyboardRequested = false.obs;
  bool _usingPhysicalChatInput = false;

  Rx<VoiceCallStatus> get voiceCallStatus => _voiceCallStatus;
  RxBool get softKeyboardRequested => _softKeyboardRequested;

  TextEditingController textController = TextEditingController();
  RxInt mobileUnreadSum = 0.obs;
  MessageKey? latestReceivedKey;

  Offset chatWindowPosition = Offset(20, 80);

  void setChatWindowPosition(Offset position) {
    chatWindowPosition = position;
    notifyListeners();
  }

  @override
  void dispose() {
    inputNode.removeListener(_updateChatInputControl);
    _restoreChatInputControl();
    textController.dispose();
    super.dispose();
  }

  final ChatUser me = ChatUser(
    id: Uuid().v4().toString(),
    firstName: translate("Me"),
  );

  late final Map<MessageKey, MessageBody> _messages = {};

  MessageKey _currentKey = MessageKey('', -2); // -2 is invalid value

  Map<MessageKey, MessageBody> get messages => _messages;

  MessageKey get currentKey => _currentKey;

  void setOverlayState(BlockableOverlayState blockableOverlayState) {
    _blockableOverlayState = blockableOverlayState;

    _blockableOverlayState.addMiddleBlockedListener((v) {
      if (!v) {
        isWindowFocus.value = false;
        if (isWindowFocus.value) {
          isWindowFocus.toggle();
        }
      }
    });
  }

  final WeakReference<FFI> parent;

  late final SessionID sessionId;
  late FocusNode inputNode;

  ChatModel(this.parent) {
    sessionId = parent.target!.sessionId;
    inputNode = FocusNode(
      onKey: (_, event) {
        bool isShiftPressed = event.isKeyPressed(LogicalKeyboardKey.shiftLeft);
        bool isEnterPressed = event.isKeyPressed(LogicalKeyboardKey.enter);

        // don't send empty messages
        if (isEnterPressed && isEnterPressed && textController.text.isEmpty) {
          return KeyEventResult.handled;
        }

        if (isEnterPressed && !isShiftPressed) {
          final ChatMessage message = ChatMessage(
            text: textController.text,
            user: me,
            createdAt: DateTime.now(),
          );
          if (isConnManager) {
            checkSend(() {
              send(message);
              textController.clear();
            });
          } else {
            send(message);
            textController.clear();
          }
          return KeyEventResult.handled;
        }

        return KeyEventResult.ignored;
      },
    );
  }

  ChatUser? get currentUser => _messages[_currentKey]?.chatUser;

  showChatIconOverlay({Offset offset = const Offset(200, 50)}) {
    if (chatIconOverlayEntry != null) {
      chatIconOverlayEntry!.remove();
    }
    // mobile check navigationBar
    final bar = navigationBarKey.currentWidget;
    if (bar != null) {
      if ((bar as BottomNavigationBar).currentIndex == 1) {
        return;
      }
    }

    final overlayState = _blockableOverlayState.state;
    if (overlayState == null) return;

    final overlay = OverlayEntry(builder: (context) {
      return DraggableFloatWidget(
        config: DraggableFloatWidgetBaseConfig(
          initPositionYInTop: false,
          initPositionYMarginBorder: 100,
          borderTopContainTopBar: true,
        ),
        child: FloatingActionButton(
          onPressed: () {
            if (chatWindowOverlayEntry == null) {
              showChatWindowOverlay();
            } else {
              hideChatWindowOverlay();
            }
          },
          backgroundColor: Theme.of(context).colorScheme.primary,
          child: SvgPicture.asset('assets/chat2.svg'),
        ),
      );
    });
    overlayState.insert(overlay);
    chatIconOverlayEntry = overlay;
  }

  hideChatIconOverlay() {
    if (chatIconOverlayEntry != null) {
      chatIconOverlayEntry!.remove();
      chatIconOverlayEntry = null;
    }
  }

  showChatWindowOverlay(
      {Offset? chatInitPos, bool requestSoftKeyboard = true}) {
    if (chatWindowOverlayEntry != null) return;
    isWindowFocus.value = true;
    _blockableOverlayState.setMiddleBlocked(true);

    final overlayState = _blockableOverlayState.state;
    if (overlayState == null) return;
    if (isMobile) {
      _softKeyboardRequested.value = requestSoftKeyboard;
      gFFI.invokeMethod("enable_soft_keyboard", true);
    }
    if (isMobile &&
        !gFFI.chatModel.currentKey.isOut && // not in remote page
        gFFI.chatModel.latestReceivedKey != null) {
      gFFI.chatModel.changeCurrentKey(gFFI.chatModel.latestReceivedKey!);
      gFFI.chatModel.mobileClearClientUnread(gFFI.chatModel.currentKey.connId);
    }
    final overlay = OverlayEntry(builder: (context) {
      final size = MediaQuery.sizeOf(context);
      return Listener(
          onPointerDown: (event) {
            _requestChatSoftKeyboard(event);
            if (!isWindowFocus.value) {
              isWindowFocus.value = true;
              _blockableOverlayState.setMiddleBlocked(true);
            }
          },
          child: DraggableChatWindow(
              position: chatInitPos ?? chatWindowPosition,
              width: isDesktop ? size.width.clamp(0.0, 304.0) : 250,
              height: isDesktop
                  ? (size.height - kDesktopRemoteTabBarHeight)
                      .clamp(0.0, 558.0)
                  : 350,
              chatModel: this));
    });
    overlayState.insert(overlay);
    chatWindowOverlayEntry = overlay;
    if (isMobile && !requestSoftKeyboard) {
      inputNode.addListener(_updateChatInputControl);
      _updateChatInputControl();
    }
    requestChatInputFocus();
  }

  hideChatWindowOverlay() {
    if (chatWindowOverlayEntry != null) {
      _blockableOverlayState.setMiddleBlocked(false);
      chatWindowOverlayEntry!.remove();
      chatWindowOverlayEntry = null;
      _softKeyboardRequested.value = false;
      inputNode.removeListener(_updateChatInputControl);
      _restoreChatInputControl();
      return;
    }
  }

  _isChatOverlayHide() =>
      ((!(isDesktop || isWebDesktop) && chatIconOverlayEntry == null) ||
          chatWindowOverlayEntry == null);

  toggleChatOverlay({Offset? chatInitPos, bool requestSoftKeyboard = true}) {
    if (_isChatOverlayHide()) {
      if (!isMobile) gFFI.invokeMethod("enable_soft_keyboard", true);
      if (!(isDesktop || isWebDesktop)) {
        showChatIconOverlay();
      }
      showChatWindowOverlay(
          chatInitPos: chatInitPos, requestSoftKeyboard: requestSoftKeyboard);
    } else {
      hideChatIconOverlay();
      hideChatWindowOverlay();
    }
  }

  hideChatOverlay() {
    if (!_isChatOverlayHide()) {
      hideChatIconOverlay();
      hideChatWindowOverlay();
    }
  }

  void loadPanelChat(MessageKey key, Map<String, dynamic> data) {
    if (_currentKey.connId != key.connId) textController.clear();
    final history = (data['messages'] as List? ?? []).map((entry) {
      final message = ChatMessage.fromJson(entry);
      if (message.user.id == data['me']) message.user = me;
      message.createdAt = message.createdAt.toLocal();
      return message;
    }).toList();
    _messages[key] = MessageBody(ChatUser(id: key.peerId), history);
    changeCurrentKey(key);
  }

  void sendPanelChat(MessageKey key, String text) {
    if (text.trim().isEmpty) return;
    bind.cmSendChat(connId: key.connId, msg: text);
    insertMessage(
        key, ChatMessage(text: text, user: me, createdAt: DateTime.now()));
    notifyListeners();
    parent.target?.serverModel.sendPanelSnapshot();
  }

  changeCurrentKey(MessageKey key) {
    updateConnIdOfKey(key);
    String? peerName;
    if (key.connId == clientModeID) {
      peerName = parent.target?.ffiModel.pi.username;
    } else {
      peerName = parent.target?.serverModel.clients
          .firstWhereOrNull((client) => client.peerId == key.peerId)
          ?.name;
    }
    if (!_messages.containsKey(key)) {
      final chatUser = ChatUser(
        id: key.peerId,
        firstName: peerName,
      );
      _messages[key] = MessageBody(chatUser, []);
    } else {
      if (peerName != null && peerName.isNotEmpty) {
        _messages[key]?.chatUser.firstName = peerName;
      }
    }
    _currentKey = key;
    notifyListeners();
    mobileClearClientUnread(key.connId);
  }

  receive(int id, String text) async {
    final session = parent.target;
    if (session == null) {
      debugPrint("Failed to receive msg, session state is null");
      return;
    }
    if (text.isEmpty) return;
    String? peerId;
    if (id == clientModeID) {
      peerId = session.id;
    } else {
      peerId = session.serverModel.clients
          .firstWhereOrNull((e) => e.id == id)
          ?.peerId;
    }
    if (peerId == null) {
      debugPrint("Failed to receive msg, peerId is null");
      return;
    }

    final messagekey = MessageKey(peerId, id);

    // mobile: first message show overlay icon
    if (!isDesktop && chatIconOverlayEntry == null) {
      showChatIconOverlay();
    }
    late final ChatUser chatUser;
    if (id == clientModeID) {
      chatUser = ChatUser(
        firstName: session.ffiModel.pi.username,
        id: peerId,
      );

      // All displays receive the message. Only one tab should show the alert.
      final controller = isDesktop && Get.isRegistered<DesktopTabController>()
          ? Get.find<DesktopTabController>()
          : null;
      final state = controller?.state.value;
      final selected =
          state == null || state.tabs.isEmpty ? null : state.selectedTabInfo;
      final target = selected?.peerId == peerId
          ? selected
          : state?.tabs.firstWhereOrNull((tab) => tab.peerId == peerId);
      if (controller == null || target?.key == session.tabKey) {
        if (_isChatOverlayHide()) await toggleChatOverlay();
        if (controller != null) {
          final minimized =
              await WindowController.fromWindowId(stateGlobal.windowId)
                  .isMinimized();
          if (minimized) windowOnTop(stateGlobal.windowId);
          if (target != selected && controller.widget(session.tabKey) != null) {
            if (minimized) {
              controller.jumpToByKey(session.tabKey);
            } else {
              UnreadChatCountState.find(session.tabKey).value += 1;
            }
          }
        }
      }
    } else {
      final client = session.serverModel.clients
          .firstWhereOrNull((client) => client.id == id);
      if (client == null) {
        debugPrint("Failed to receive msg, client is null");
        return;
      }
      if (desktopType == DesktopType.cm) {
        if (client.disconnected || !client.authorized) return;
        chatUser = ChatUser(id: client.peerId, firstName: client.name);
        insertMessage(messagekey,
            ChatMessage(text: text, user: chatUser, createdAt: DateTime.now()));
        session.serverModel.showChatBubble(client);
        notifyListeners();
        return;
      }
      if (!isDesktop) {
        if (HomePage.homeKey.currentState?.isChatPageCurrentTab != true ||
            _currentKey != messagekey) {
          client.unreadChatMessageCount.value += 1;
          mobileUpdateUnreadSum();
        }
      }
      chatUser = ChatUser(id: client.peerId, firstName: client.name);
    }
    insertMessage(messagekey,
        ChatMessage(text: text, user: chatUser, createdAt: DateTime.now()));
    if (id == clientModeID || _currentKey.peerId.isEmpty) {
      // client or invalid
      _currentKey = messagekey;
      mobileClearClientUnread(messagekey.connId);
    }
    latestReceivedKey = messagekey;
    notifyListeners();
  }

  void checkSend(VoidCallback callback) {
    final id = _currentKey.connId;
    final text = textController.text;
    if (desktopType == DesktopType.main && isConnManager) {
      // The CM verifies the local click against the owning connection.
      if (parent.target?.serverModel.clients
              .any((c) => c.id == id && c.authorized && !c.disconnected) ==
          true) {
        callback();
      }
      return;
    }
    checkClickTime(id, () {
      if (_currentKey.connId == id &&
          textController.text == text &&
          parent.target?.serverModel.clients
                  .any((client) => client.id == id && !client.disconnected) ==
              true) {
        callback();
      }
    });
  }

  send(ChatMessage message) {
    String trimmedText = message.text.trim();
    if (trimmedText.isEmpty) {
      return;
    }
    message.text = trimmedText;
    if (desktopType == DesktopType.main && isConnManager) {
      parent.target?.serverModel
          .panelAction(_currentKey.connId, 'chat', text: trimmedText);
      return;
    }
    if (desktopType == DesktopType.cm) {
      sendPanelChat(_currentKey, trimmedText);
      inputNode.requestFocus();
      return;
    }
    insertMessage(_currentKey, message);
    if (_currentKey.connId == clientModeID && parent.target != null) {
      bind.sessionSendChat(sessionId: sessionId, text: message.text);
    } else {
      bind.cmSendChat(connId: _currentKey.connId, msg: message.text);
    }

    notifyListeners();
    inputNode.requestFocus();
  }

  insertMessage(MessageKey key, ChatMessage message) {
    // Incoming tabs may share a peer. Only selecting a tab changes the reply target.
    if (desktopType != DesktopType.cm) updateConnIdOfKey(key);
    if (!_messages.containsKey(key)) {
      _messages[key] = MessageBody(message.user, []);
    }
    _messages[key]?.insert(message);
  }

  updateConnIdOfKey(MessageKey key) {
    if (_messages.keys
            .toList()
            .firstWhereOrNull((e) => e == key && e.connId != key.connId) !=
        null) {
      final value = _messages.remove(key);
      if (value != null) {
        _messages[key] = value;
      }
    }
    if (_currentKey == key || _currentKey.peerId.isEmpty) {
      _currentKey = key; // hash != assign
    }
  }

  void mobileUpdateUnreadSum() {
    if (!isMobile) return;
    var sum = 0;
    parent.target?.serverModel.clients
        .map((e) => sum += e.unreadChatMessageCount.value)
        .toList();
    Future.delayed(Duration.zero, () {
      mobileUnreadSum.value = sum;
    });
  }

  void mobileClearClientUnread(int id) {
    if (!isMobile) return;
    final client = parent.target?.serverModel.clients
        .firstWhereOrNull((client) => client.id == id);
    if (client != null) {
      Future.delayed(Duration.zero, () {
        client.unreadChatMessageCount.value = 0;
        mobileUpdateUnreadSum();
      });
    }
  }

  close() {
    hideChatIconOverlay();
    hideChatWindowOverlay();
    notifyListeners();
  }

  resetClientMode() {
    _messages[clientModeID]?.clear();
  }

  void requestChatInputFocus() {
    Timer(Duration(milliseconds: 100), () {
      if (inputNode.hasListeners && inputNode.canRequestFocus) {
        inputNode.requestFocus();
      }
    });
  }

  void _requestChatSoftKeyboard(PointerDownEvent event) {
    if (!isMobile || _softKeyboardRequested.value) return;
    inputNode.context?.visitAncestorElements((element) {
      if (element.widget is! TextField) return true;
      final box = element.findRenderObject();
      if (box is! RenderBox) return false;
      final bounds = box.localToGlobal(Offset.zero) & box.size;
      if (!bounds.contains(event.position)) return false;
      _softKeyboardRequested.value = true;
      _restoreChatInputControl();
      // Reconnect so the platform receives the keyboard type instead of none.
      inputNode.unfocus(disposition: UnfocusDisposition.previouslyFocusedChild);
      scheduleMicrotask(() {
        if (chatWindowOverlayEntry != null && _softKeyboardRequested.value) {
          inputNode.requestFocus();
        }
      });
      return false;
    });
  }

  void _updateChatInputControl() {
    final physicalChatFocused = chatWindowOverlayEntry != null &&
        inputNode.hasFocus &&
        !_softKeyboardRequested.value;
    if (!physicalChatFocused) {
      _restoreChatInputControl();
      return;
    }
    if (_usingPhysicalChatInput) return;
    _usingPhysicalChatInput = true;
    // Keep the platform text-input connection for physical editing, without IME UI.
    TextInput.setInputControl(null);
  }

  void _restoreChatInputControl() {
    if (!_usingPhysicalChatInput) return;
    _usingPhysicalChatInput = false;
    TextInput.restorePlatformInputControl();
  }

  void onVoiceCallWaiting() {
    _voiceCallStatus.value = VoiceCallStatus.waitingForResponse;
  }

  void onVoiceCallStarted() {
    _voiceCallStatus.value = VoiceCallStatus.connected;
    if (isAndroid) {
      parent.target?.invokeMethod("on_voice_call_started");
    }
  }

  void onVoiceCallClosed(String reason) {
    _voiceCallStatus.value = VoiceCallStatus.notStarted;
    if (isAndroid) {
      // We can always invoke "on_voice_call_closed"
      // no matter if the `_voiceCallStatus` was `VoiceCallStatus.notStarted` or not.
      parent.target?.invokeMethod("on_voice_call_closed");
    }
  }

  void onVoiceCallIncoming() {
    if (isConnManager) {
      _voiceCallStatus.value = VoiceCallStatus.incoming;
    }
  }

  void closeVoiceCall() {
    bind.sessionCloseVoiceCall(sessionId: sessionId);
  }
}

enum VoiceCallStatus {
  notStarted,
  waitingForResponse,
  connected,
  // Connection manager only.
  incoming
}
