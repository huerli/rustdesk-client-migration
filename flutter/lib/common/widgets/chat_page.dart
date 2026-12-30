import 'package:dash_chat_2/dash_chat_2.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/models/chat_model.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';

import '../../mobile/pages/home_page.dart';
import '../../mobile/widgets/mobile_menu_button.dart';
import 'client_palette.dart';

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
    MobileMenuButton<MessageKey>(
        title: translate("Switch conversation"),
        icon: unreadTopRightBuilder(gFFI.chatModel.mobileUnreadSum,
            icon: Icon(Icons.group)),
        items: () {
          // only mobile need [appBarActions], just bind gFFI.chatModel
          final chatModel = gFFI.chatModel;
          return chatModel.messages.entries.map((entry) {
            final key = entry.key;
            final user = entry.value.chatUser;
            final client = gFFI.serverModel.clients
                .firstWhereOrNull((e) => e.id == key.connId);
            final connected =
                gFFI.serverModel.clients.any((e) => e.id == key.connId);
            return MobileChoice<MessageKey>(key, user.firstName ?? user.id,
              child: Row(
                children: [
                  Icon(
                          key.isOut
                              ? Icons.call_made_rounded
                              : Icons.call_received_rounded,
                          color: MyTheme.accent)
                      .marginOnly(right: 6),
                  Expanded(
                      child: Text("${user.firstName ?? ''}   ${user.id}",
                          maxLines: 1, overflow: TextOverflow.ellipsis)),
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
            );
          }).toList();
        },
        onSelected: (key) {
          if (gFFI.chatModel.messages.containsKey(key)) {
            HomePage.homeKey.currentState?.openConversation(key);
          }
        })
  ];

  @override
  Widget build(BuildContext context) {
    final p = ClientPalette.of(context);
    return ChangeNotifierProvider.value(
      value: chatModel,
      child: Container(
        color: p.surface,
        child: Consumer<ChatModel>(
          builder: (context, chatModel, child) {
            final readOnly =
                (type == ChatPageType.desktopCM || type == ChatPageType.mobileMain) &&
                    (chatModel.currentUser == null ||
                        gFFI.serverModel.clients.every((client) =>
                            client.id != chatModel.currentKey.connId ||
                            client.peerId != chatModel.currentKey.peerId ||
                            !client.authorized ||
                            client.disconnected));
            return Stack(
              children: [
                LayoutBuilder(builder: (context, constraints) {
                  final chat = DashChat(
                    onSend: chatModel.send,
                    currentUser: chatModel.me,
                    messages: chatModel
                            .messages[chatModel.currentKey]?.chatMessages ??
                        [],
                    readOnly: readOnly,
                    inputOptions: InputOptions(
                      focusNode: chatModel.inputNode,
                      textController: chatModel.textController,
                      inputTextStyle: TextStyle(
                          fontSize: 14,
                          color: Theme.of(context).textTheme.titleLarge?.color),
                      inputDecoration: InputDecoration(
                        isDense: true,
                        hintText: translate('Write a message'),
                        filled: true,
                        fillColor: p.subtleSurface,
                        contentPadding: EdgeInsets.all(10),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10.0),
                          borderSide: const BorderSide(
                            width: 1,
                            style: BorderStyle.solid,
                          ),
                        ),
                      ),
                      sendButtonBuilder: (send) => defaultSendButton(
                        padding:
                            EdgeInsets.symmetric(horizontal: 6, vertical: 0),
                        color: p.brand,
                        icon: Icons.send_rounded,
                      )(chatModel.isConnManager
                          ? () => chatModel.checkSend(send)
                          : send),
                    ),
                    messageOptions: MessageOptions(
                      showOtherUsersAvatar: false,
                      showOtherUsersName: false,
                      textColor: Colors.white,
                      maxWidth: constraints.maxWidth * 0.7,
                      messageTextBuilder: (message, _, __) {
                        final isOwnMessage = message.user.id == chatModel.me.id;
                        return Column(
                          crossAxisAlignment: isOwnMessage
                              ? CrossAxisAlignment.end
                              : CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(message.text,
                                style: TextStyle(
                                    color:
                                        isOwnMessage ? Colors.white : p.title,
                                    height: 1.45)),
                            Text(
                              "${message.createdAt.hour}:${message.createdAt.minute.toString().padLeft(2, '0')}",
                              style: TextStyle(
                                color: isOwnMessage ? Colors.white70 : p.muted,
                                fontSize: 10,
                              ),
                            ).marginOnly(top: 3),
                          ],
                        );
                      },
                      messageDecorationBuilder:
                          (message, previousMessage, nextMessage) {
                        final isOwnMessage = message.user.id == chatModel.me.id;
                        return defaultMessageDecoration(
                          color: isOwnMessage ? p.brandSolid : p.trackSurface,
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

class MobileConversationList extends StatelessWidget {
  final String filter;
  final ValueChanged<MessageKey> onOpen;
  const MobileConversationList(
      {super.key, required this.filter, required this.onOpen});

  @override
  Widget build(BuildContext context) {
    final p = ClientPalette.of(context);
    final chat = gFFI.chatModel;
    return ListenableBuilder(
      listenable: Listenable.merge([chat, gFFI.serverModel]),
      builder: (context, _) {
        final query = filter.trim().toLowerCase();
        final entries = chat.messages.entries.where((entry) {
          final user = entry.value.chatUser;
          final last = entry.value.chatMessages.firstOrNull;
          return query.isEmpty ||
              [user.firstName ?? '', user.id, last?.text ?? '']
                  .any((v) => v.toLowerCase().contains(query));
        }).toList();
        int recent(MessageBody value) =>
            value.chatMessages.firstOrNull?.createdAt.millisecondsSinceEpoch ??
            0;
        entries.sort((a, b) => recent(b.value).compareTo(recent(a.value)));
        if (entries.isEmpty) {
          return Center(
              child: SingleChildScrollView(
            child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.forum_outlined, size: 34, color: p.muted),
                  const SizedBox(height: 12),
                  Text(
                      translate(query.isEmpty
                          ? 'No conversations yet'
                          : 'No matching conversations'),
                      style: TextStyle(color: p.label),
                      textAlign: TextAlign.center),
                ])),
          ));
        }
        return ListView.separated(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          separatorBuilder: (context, index) =>
              Divider(height: 1, color: p.border, indent: 73, endIndent: 16),
          itemCount: entries.length,
          itemBuilder: (context, index) {
            final entry = entries[index];
            final user = entry.value.chatUser;
            final last = entry.value.chatMessages.firstOrNull;
            final name = (user.firstName ?? '').trim().isEmpty
                ? user.id
                : user.firstName!;
            final client = gFFI.serverModel.clients.firstWhereOrNull((c) =>
                c.id == entry.key.connId && c.peerId == entry.key.peerId);
            final online =
                client != null && client.authorized && !client.disconnected;
            final time = last?.createdAt.toLocal();
            final locale = MaterialLocalizations.of(context);
            return InkWell(
              onTap: () => onOpen(entry.key),
              child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                  child: Row(children: [
                    Stack(children: [
                      CircleAvatar(
                          backgroundColor:
                              online ? p.primaryBg : p.trackSurface,
                          radius: 22,
                          foregroundColor: online ? p.primaryFg : p.muted,
                          child: Text(name.isEmpty
                              ? '?'
                              : name.characters.first.toUpperCase())),
                      Positioned(
                          right: 0,
                          bottom: 0,
                          child: Container(
                              height: 10,
                              width: 10,
                              decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: online ? p.successFg : p.muted,
                                  border:
                                      Border.all(color: p.surface, width: 2)))),
                    ]),
                    const SizedBox(width: 13),
                    Expanded(
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                          Text(name,
                              style: TextStyle(
                                  fontSize: 15,
                                  color: p.title,
                                  fontWeight: FontWeight.w600),
                              overflow: TextOverflow.ellipsis,
                              maxLines: 1),
                          const SizedBox(height: 4),
                          Text(last?.text ?? user.id,
                              style: TextStyle(fontSize: 13, color: p.muted),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis),
                        ])),
                    const SizedBox(width: 9),
                    Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          if (time != null)
                            Text(
                                DateUtils.isSameDay(DateTime.now(), time)
                                    ? locale.formatTimeOfDay(
                                        TimeOfDay.fromDateTime(time))
                                    : locale.formatShortMonthDay(time),
                                style: TextStyle(fontSize: 11, color: p.muted)),
                          if (client != null)
                            unreadMessageCountBuilder(
                                client.unreadChatMessageCount),
                        ]),
                  ])),
            );
          },
        );
      },
    );
  }
}
