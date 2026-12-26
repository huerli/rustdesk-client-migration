part of 'server_page.dart';

extension _MacCmCard on ConnectionManagerState {
  bool _hasMacSidePage(Client client) =>
      client.authorized &&
      (client.type_() == ClientType.remote ||
          client.type_() == ClientType.camera ||
          client.type_() == ClientType.file);

  List<_PermissionItem> _macPermissions(Client client) {
    if (!_supportsPermissions(client)) return const [];
    final items = _buildPermissionItems(client);
    if (client.type_() == ClientType.remote) {
      // Keep file transfer beside audio, matching the menu bar layout.
      items.insert(2, items.removeAt(3));
    }
    return items;
  }

  Map<String, dynamic> _macStatusPayload() {
    final server = gFFI.serverModel;
    final clients = server.clients.where((c) => !c.disconnected).toList();
    _syncElapsedTimers(clients);
    final client = _resolveActiveClient(server);
    if (client == null || clients.isEmpty) return {'visible': false};
    final pending = clients.any((c) => !c.authorized);
    final incoming = clients.any((c) => c.incomingVoiceCall);
    final unread = clients.any((c) => c.unreadChatMessageCount.value > 0);
    final name = client.name.isEmpty ? client.peerId : client.name;
    final status =
        client.authorized ? _formatElapsed(client) : translate('Waiting');
    final side = _hasMacSidePage(client);
    final chat = side && gFFI.chatModel.isShowCMSidePage;
    final rows = (_macPermissions(client).length + 1) ~/ 2;
    double height = 90 + (clients.length > 1 ? 40.0 : 0.0);
    height += _computeContextualStripHeight(client, server, false);
    if (chat) {
      height += 280;
    } else {
      if (rows > 0) height += rows * 34 + 20;
      if (!client.authorized) {
        height += 78;
      } else if (side) {
        height += 40;
      }
    }
    return {
      'visible': !server.hideCm || pending || incoming,
      'open': server.cmTopBarCardVisible,
      'height': min(420.0, height),
      'count': clients.length,
      'label': 'RustDesk · $name · $status',
      'icon': pending
          ? 'pending'
          : incoming || client.inVoiceCall
              ? 'voice'
              : unread
                  ? 'connected_unread'
                  : 'connected',
    };
  }

  Widget _macCard(
      BuildContext context, _CmPalette p, ServerModel server, Client client) {
    final clients = server.clients.where((c) => !c.disconnected).toList();
    final side = _hasMacSidePage(client);
    final chat = side && gFFI.chatModel.isShowCMSidePage;
    final items = _macPermissions(client);
    final name = client.name.isEmpty ? client.peerId : client.name;
    final type = _clientTypeBadgeText(client);
    final contextual = _buildContextualStrip(
      context: context,
      palette: p,
      serverModel: server,
      client: client,
      canElevate: false,
    );
    void checked(VoidCallback action) {
      checkClickTime(client.id, () {
        if (mounted &&
            !client.disconnected &&
            server.clients.contains(client) &&
            _resolveActiveClient(server) == client &&
            server.cmTopBarCardVisible) {
          action();
        }
      });
    }

    final header = Column(mainAxisSize: MainAxisSize.min, children: [
      if (clients.length > 1) _macTabs(p, server, clients, client),
      SizedBox(
          height: 90,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 15),
            child:
                Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Row(children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                        colors: [p.brandBlue, p.brandBlueHover],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(Icons.desktop_mac_outlined,
                      color: Colors.white, size: 21),
                ),
                const SizedBox(width: 10),
                Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Tooltip(
                          message: name,
                          child: Text(name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: p.textPrimary))),
                      const SizedBox(height: 2),
                      Text('ID  ${client.peerId}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 11.5, color: p.textSecondary)),
                    ])),
                if (client.authorized)
                  _CmHoverButton(
                      height: 27,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      borderRadius: 7,
                      bgColor: p.dangerSoftBg,
                      hoverBgColor: p.dangerHoverBg,
                      onTap: () => checked(
                          () => bind.cmCloseConnection(connId: client.id)),
                      child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 86),
                          child: Text(translate('Disconnect'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: 12, color: p.dangerRed)))),
              ]),
              const SizedBox(height: 10),
              Row(children: [
                Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: client.authorized
                            ? p.connectedGreen
                            : p.pendingAmber)),
                const SizedBox(width: 7),
                Expanded(
                    child: Text(
                        [
                          translate(
                              client.authorized ? 'Connected' : 'Waiting'),
                          if (type != null) type,
                          if (client.authorized) _formatElapsed(client)
                        ].join('  '),
                        style: TextStyle(
                            color: p.textSecondary,
                            fontSize: 12,
                            fontFeatures: const [FontFeature.tabularFigures()]),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis)),
              ]),
            ]),
          )),
      if (contextual != null) contextual,
    ]);

    Widget navigation() {
      final file = client.type_() == ClientType.file;
      final unread = client.unreadChatMessageCount.value;
      return _CmHoverButton(
        height: 40,
        padding: const EdgeInsets.symmetric(horizontal: 15),
        borderRadius: 0,
        bgColor: p.surfaceBg,
        hoverBgColor: p.hoverBg,
        onTap: () => checked(() {
          if (chat) {
            gFFI.chatModel.closeCMSidePageSilently();
          } else if (file) {
            gFFI.chatModel.toggleCMFilePage();
          } else {
            client.unreadChatMessageCount.value = 0;
            gFFI.chatModel
                .toggleCMChatPage(MessageKey(client.peerId, client.id));
          }
        }),
        child: Row(children: [
          Icon(
              chat
                  ? Icons.chevron_left
                  : file
                      ? Icons.swap_vert
                      : Icons.chat_bubble_outline,
              color: p.textPrimary,
              size: 16),
          const SizedBox(width: 8),
          Expanded(
              child: Text(
                  translate(chat
                      ? 'Back'
                      : file
                          ? 'Transfer file'
                          : 'Chat'),
                  style: TextStyle(fontSize: 13, color: p.textPrimary))),
          if (!chat && unread > 0)
            Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                    color: p.dangerRed,
                    borderRadius: BorderRadius.circular(10)),
                child: Text('$unread',
                    style: const TextStyle(fontSize: 11, color: Colors.white))),
          if (!chat)
            Icon(Icons.chevron_right, size: 16, color: p.textSecondary),
        ]),
      );
    }

    if (chat) {
      final page = buildSidePage(client);
      return Column(children: [
        _wrapControlSecurity(header),
        Expanded(
            child: allowRemoteCMModification()
                ? page
                : buildRemoteBlock(
                    child: page, block: _sidePageBlock, mask: true)),
        _wrapControlSecurity(navigation()),
      ]);
    }
    return _wrapControlSecurity(SingleChildScrollView(
      controller: _cardScrollController,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        header,
        if (items.isNotEmpty) _macSwitches(p, client, items),
        if (!client.authorized)
          _macRequest(p, server, client, checked)
        else if (side)
          navigation(),
      ]),
    ));
  }

  Widget _macTabs(
      _CmPalette p, ServerModel server, List<Client> clients, Client active) {
    Widget tab(Client client) {
      final label = client.name.isEmpty ? client.peerId : client.name;
      final selected = active == client;
      final unread = client.unreadChatMessageCount.value;
      return Tooltip(
          message: label,
          child: _CmHoverButton(
            height: 25,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            borderRadius: 6,
            bgColor: selected ? p.cardBg : Colors.transparent,
            hoverBgColor: p.hoverBg,
            onTap: () => checkClickTime(client.id, () {
              if (!mounted ||
                  client.disconnected ||
                  !server.clients.contains(client)) return;
              gFFI.chatModel.closeCMSidePageSilently();
              _selectSession(server, server.clients.indexOf(client), client);
            }),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (!client.authorized || unread > 0 || client.incomingVoiceCall)
                Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: Icon(Icons.circle,
                        size: 6,
                        color: !client.authorized
                            ? p.pendingAmber
                            : client.incomingVoiceCall
                                ? p.brandBlue
                                : p.dangerRed)),
              Flexible(
                  child: Text(label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 12,
                          color: p.textPrimary,
                          fontWeight:
                              selected ? FontWeight.w600 : FontWeight.normal))),
            ]),
          ));
    }

    return Container(
      height: 31,
      margin: const EdgeInsets.fromLTRB(12, 9, 12, 0),
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
          color: p.hoverBg, borderRadius: BorderRadius.circular(8)),
      child: clients.length <= 3
          ? Row(children: [for (final c in clients) Expanded(child: tab(c))])
          : ListView.builder(
              controller: _sessionStripScrollController,
              scrollDirection: Axis.horizontal,
              itemCount: clients.length,
              itemExtent: 92,
              itemBuilder: (_, i) => tab(clients[i])),
    );
  }

  Widget _macSwitches(
      _CmPalette p, Client client, List<_PermissionItem> items) {
    Widget toggle(_PermissionItem item) {
      void change() =>
          _handleTopBarAction('toggle_perm:${client.id}:${item.key}');
      return Expanded(
          child: Tooltip(
              message: item.label,
              child: Semantics(
                toggled: item.enabled,
                enabled: _canModifyPermission,
                child: _CmHoverButton(
                    height: 34,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    borderRadius: 6,
                    bgColor: Colors.transparent,
                    hoverBgColor: p.hoverBg,
                    enabled: _canModifyPermission,
                    onTap: _canModifyPermission ? change : null,
                    child: Row(children: [
                      Expanded(
                          child: Text(item.label,
                              style: TextStyle(
                                  fontSize: 11.5, color: p.textPrimary),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis)),
                      const SizedBox(width: 4),
                      AnimatedContainer(
                          duration: const Duration(milliseconds: 140),
                          width: 29,
                          height: 17,
                          padding: const EdgeInsets.all(2),
                          alignment: item.enabled
                              ? Alignment.centerRight
                              : Alignment.centerLeft,
                          decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(10),
                              color: item.enabled
                                  ? p.connectedGreen
                                  : p.borderStrong),
                          child: const DecoratedBox(
                              decoration: BoxDecoration(
                                  color: Colors.white, shape: BoxShape.circle),
                              child: SizedBox.square(dimension: 13))),
                    ])),
              )));
    }

    return Container(
      padding: const EdgeInsets.symmetric(vertical: 4),
      margin: const EdgeInsets.fromLTRB(13, 0, 13, 12),
      decoration: BoxDecoration(
          color: p.surfaceBg, borderRadius: BorderRadius.circular(9)),
      child: Column(children: [
        for (int i = 0; i < items.length; i += 2)
          Row(children: [
            toggle(items[i]),
            if (i + 1 < items.length) toggle(items[i + 1]) else const Spacer()
          ]),
      ]),
    );
  }

  Widget _macRequest(_CmPalette p, ServerModel server, Client client,
      void Function(VoidCallback) checked) {
    Widget response(bool accept) => Expanded(
            child: _CmHoverButton(
          height: 32,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          borderRadius: 8,
          bgColor: accept ? p.brandBlue : p.surfaceBg,
          hoverBgColor: accept ? p.brandBlueHover : p.hoverBg,
          onTap: () => checked(() {
            if (client.authorized) return;
            if (accept) {
              if (server.approveMode != 'password') {
                server.sendLoginResponse(client, true);
              }
            } else {
              bind.cmCloseConnection(connId: client.id);
            }
          }),
          child: Text(translate(accept ? 'Accept' : 'Decline'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 13, color: accept ? Colors.white : p.textPrimary)),
        ));
    return SizedBox(
        height: 78,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 15),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(translate('Request access to your device'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, color: p.textPrimary)),
            const SizedBox(height: 10),
            Row(children: [
              response(false),
              if (server.approveMode != 'password') ...[
                const SizedBox(width: 9),
                response(true)
              ],
            ]),
          ]),
        ));
  }
}
