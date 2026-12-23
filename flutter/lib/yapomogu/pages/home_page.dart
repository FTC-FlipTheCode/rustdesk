import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:window_manager/window_manager.dart';
import '../agent_controller.dart';
import '../theme.dart';
import 'package:flutter_hbb/common.dart' show gFFI;
import 'package:flutter_hbb/yapomogu/pages/chat_page.dart';
import 'package:flutter_hbb/yapomogu/pages/tickets_page.dart' show StatusPill, ticketDate;
import '../bridge_client.dart';
import 'package:flutter_hbb/yapomogu/pages/sysinfo_page.dart';
import 'banner_view.dart';

enum AgentTab { home, chat, tickets, sysinfo }

class AgentHomePage extends StatefulWidget {
  const AgentHomePage({super.key});
  @override
  State<AgentHomePage> createState() => _AgentHomePageState();
}

class _AgentHomePageState extends State<AgentHomePage> with WindowListener {
  AgentTab _tab = AgentTab.home;
  // Chat counts as read only while its tab is selected AND the window is in front of the client
  // (not minimised, not hidden to the tray, not behind another app).
  bool _windowActive = true;

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    windowManager.isFocused().then((focused) {
      if (!mounted) return;
      _windowActive = focused;
      _syncChatVisible();
    }).catchError((_) {});
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    Get.find<AgentController>().setChatVisible(false);
    super.dispose();
  }

  void _syncChatVisible() =>
      Get.find<AgentController>().setChatVisible(_tab == AgentTab.chat && _windowActive);

  @override
  void onWindowFocus() {
    _windowActive = true;
    _syncChatVisible();
    Get.find<AgentController>().refreshIdentityIfStale(); // e.g. a new consent text (task 33)
  }

  @override
  void onWindowBlur() {
    _windowActive = false;
    _syncChatVisible();
  }

  @override
  void onWindowMinimize() => onWindowBlur();

  void _openChat({required bool history}) {
    Get.find<AgentController>().showHistory.value = history;
    _go(AgentTab.chat);
  }

  /// Every tab switch goes through here, so the unread badge knows when the chat is on screen.
  void _go(AgentTab tab) {
    setState(() => _tab = tab);
    _syncChatVisible();
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = Get.find<AgentController>();
    return Scaffold(
      backgroundColor: const Color(0xFFF6FAEC),
      body: Row(children: [
        _Sidebar(currentTab: _tab, onTabChange: _go),
        Expanded(child: _content(ctrl)),
      ]),
    );
  }

  Widget _content(AgentController ctrl) {
    switch (_tab) {
      case AgentTab.home:  return _HomeContent(ctrl: ctrl, onGoChat: () => _openChat(history: false),
          onGoTickets: () => _openChat(history: true));
      case AgentTab.chat:
      case AgentTab.tickets: // «Мои заявки» is the chat's «История» since task 43
        return const ChatPage();
      case AgentTab.sysinfo: return const SysinfoPage();
    }
  }
}

class _Sidebar extends StatelessWidget {
  final AgentTab currentTab;
  final void Function(AgentTab) onTabChange;
  const _Sidebar({required this.currentTab, required this.onTabChange});

  @override
  Widget build(BuildContext context) {
    final ctrl = Get.find<AgentController>();
    return Container(
      width: 228,
      decoration: const BoxDecoration(color: YpColors.surface, border: Border(right: BorderSide(color: YpColors.border))),
      child: Column(children: [
        // Header: logo and who this computer belongs to
        Container(
          padding: const EdgeInsets.fromLTRB(18, 18, 18, 14),
          decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: YpColors.border))),
          child: Obx(() => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const YpLogo(width: 150),
            const SizedBox(height: 14),
            Row(children: [
              _Avatar(ctrl.contactName.value),
              const SizedBox(width: 10),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(ctrl.contactName.value.isEmpty ? 'Пользователь' : ctrl.contactName.value,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: YpColors.text)),
                const SizedBox(height: 1),
                Text([ctrl.companyName.value, ctrl.branchName.value].where((x) => x.isNotEmpty).join(' · '),
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11, color: YpColors.muted)),
              ])),
            ]),
          ])),
        ),
        // Nav
        Expanded(
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Obx(() => Column(children: [
              _navItem(AgentTab.home, Icons.home_outlined, 'Главная'),
              // One place for questions (task 43): the chat, with «История» on top of it.
              _navItem(AgentTab.chat, Icons.chat_bubble_outline, 'Чат с IT-отделом',
                badge: ctrl.unreadChat.value + ctrl.tickets.where((t) => t.awaitsConfirmation).length,
                strongBadge: true),
              _navItem(AgentTab.sysinfo, Icons.computer_outlined, 'Мой компьютер'),
            ])),
          ),
        ),
        // Footer: connection to the bridge and the hotline
        Container(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 12),
          decoration: const BoxDecoration(border: Border(top: BorderSide(color: YpColors.border))),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Obx(() => Row(children: [
              Container(width: 8, height: 8, decoration: BoxDecoration(shape: BoxShape.circle,
                  color: ctrl.online.value ? YpColors.online : YpColors.offline)),
              const SizedBox(width: 8),
              Expanded(child: Text(ctrl.online.value ? 'Подключён к серверу' : 'Нет связи, переподключаемся…',
                  style: const TextStyle(fontSize: 12, color: YpColors.body))),
            ])),
            const SizedBox(height: 6),
            const Text('Горячая линия $kYpHotlinePhone', style: TextStyle(fontSize: 11, color: YpColors.muted)),
          ]),
        ),
      ]),
    );
  }

  Widget _navItem(AgentTab tab, IconData icon, String label, {int badge = 0, bool strongBadge = false}) {
    final active = currentTab == tab;
    final fg = active ? YpColors.onLime : YpColors.body;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        hoverColor: YpColors.greenTint,
        onTap: () => onTabChange(tab),
        child: Container(
          margin: const EdgeInsets.only(bottom: 2),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            color: active ? YpColors.greenSoft : Colors.transparent,
          ),
          child: Row(children: [
            Icon(icon, size: 18, color: fg),
            const SizedBox(width: 10),
            Expanded(child: Text(label, style: TextStyle(fontSize: 13, fontWeight: active ? FontWeight.w700 : FontWeight.normal, color: fg))),
            if (badge > 0)
              Container(
                constraints: const BoxConstraints(minWidth: 20),
                height: 20,
                padding: const EdgeInsets.symmetric(horizontal: 6),
                alignment: Alignment.center,
                decoration: BoxDecoration(color: strongBadge ? YpColors.green : YpColors.lime, borderRadius: BorderRadius.circular(10)),
                child: Text('$badge', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700,
                    color: strongBadge ? Colors.white : YpColors.onLime)),
              ),
          ]),
        ),
      ),
    );
  }
}

class _Avatar extends StatelessWidget {
  final String name;
  const _Avatar(this.name);
  @override
  Widget build(BuildContext context) {
    final words = name.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
    final initials = words.isEmpty ? '?' : words.take(2).map((w) => w[0]).join().toUpperCase();
    return Container(
      width: 36, height: 36,
      decoration: const BoxDecoration(shape: BoxShape.circle, color: YpColors.greenSoft),
      child: Center(child: Text(initials, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: YpColors.green))),
    );
  }
}

// ── Home content ──────────────────────────────────────────────────────────────

class _HomeContent extends StatelessWidget {
  final AgentController ctrl;
  final VoidCallback onGoChat;
  final VoidCallback onGoTickets;
  const _HomeContent({required this.ctrl, required this.onGoChat, required this.onGoTickets});

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(22),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        BannerList(ctrl: ctrl),
        Obx(() {
          final name = greetingName(ctrl.contactName.value);
          return Text(name.isEmpty ? 'Здравствуйте' : 'Здравствуйте, $name',
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: YpColors.text));
        }),
        const SizedBox(height: 16),
        Obx(() => _RemoteCard(peerId: ctrl.peerId.value)),
        const SizedBox(height: 14),
        _ChatCta(onTap: onGoChat),
        const SizedBox(height: 14),
        Obx(() => ctrl.tickets.isEmpty ? const SizedBox.shrink() : _LastTicketBar(ticket: ctrl.tickets.first, onTap: onGoTickets)),
      ]),
    );
  }
}

class _RemoteCard extends StatefulWidget {
  final String peerId;
  const _RemoteCard({required this.peerId});
  @override
  State<_RemoteCard> createState() => _RemoteCardState();
}

class _RemoteCardState extends State<_RemoteCard> {
  bool _passVisible = false;

  @override
  Widget build(BuildContext context) {
    // ID and one-time password come from RustDesk itself, so they stay current.
    final server = gFFI.serverModel;
    return AnimatedBuilder(
      animation: Listenable.merge([server.serverId, server.serverPasswd]),
      builder: (context, _) => _card(server.serverId.text, server.serverPasswd.text),
    );
  }

  Widget _card(String serverId, String password) {
    final formattedId = serverId.trim().isNotEmpty ? serverId : _formatId(widget.peerId);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 20),
      decoration: BoxDecoration(
        border: Border.all(color: YpColors.border),
        borderRadius: BorderRadius.circular(16),
        color: YpColors.surface,
      ),
      child: Row(children: [
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('ВАШ ID ДЛЯ ПОДКЛЮЧЕНИЯ', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: YpColors.muted, letterSpacing: .6)),
          const SizedBox(height: 4),
          SelectableText(formattedId, style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w800, color: YpColors.text, letterSpacing: 3, fontFeatures: [FontFeature.tabularFigures()])),
          const SizedBox(height: 8),
          Row(children: [
            const Text('Пароль сессии', style: TextStyle(fontSize: 12, color: Color(0xFF5C685A))),
            const SizedBox(width: 8),
            SelectableText(_passVisible ? password : '••••••', style: const TextStyle(fontSize: 13, fontFamily: 'monospace', color: Color(0xFF44503F))),
            const SizedBox(width: 6),
            GestureDetector(
              onTap: () => setState(() => _passVisible = !_passVisible),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(color: const Color(0xFFF3FBE3), borderRadius: BorderRadius.circular(4), border: Border.all(color: const Color(0xFFDEE8CB))),
                child: Text(_passVisible ? 'Скрыть' : 'Показать', style: const TextStyle(fontSize: 11, color: Color(0xFF44503F))),
              ),
            ),
          ]),
        ])),
        const SizedBox(width: 16),
        Container(width: 1, height: 54, color: const Color(0xFFDEE8CB)),
        const SizedBox(width: 16),
        const SizedBox(
          width: 160,
          child: Text('Продиктуйте ID технику: он подключится, только когда вы нажмёте «Принять».', style: TextStyle(fontSize: 12, color: Color(0xFF5C685A), height: 1.5)),
        ),
      ]),
    );
  }

  String _formatId(String id) {
    // Format like "483 291 047"
    if (id.length >= 9) {
      return '${id.substring(0, 3)} ${id.substring(3, 6)} ${id.substring(6)}';
    }
    return id;
  }
}

class _ChatCta extends StatelessWidget {
  final VoidCallback onTap;
  const _ChatCta({required this.onTap});
  @override
  Widget build(BuildContext context) => Material(
    color: YpColors.green,
    borderRadius: BorderRadius.circular(16),
    child: InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 18),
        child: Row(children: [
          Container(
            width: 46, height: 46,
            decoration: BoxDecoration(color: YpColors.lime, borderRadius: BorderRadius.circular(12)),
            child: const Icon(Icons.chat_bubble_outline, size: 24, color: YpColors.onLime),
          ),
          const SizedBox(width: 16),
          const Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Написать в IT-отдел', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: Colors.white)),
            SizedBox(height: 3),
            Text('Опишите проблему — техник ответит в чате', style: TextStyle(fontSize: 12, color: Color(0xFFD9F2A6))),
          ])),
          const Icon(Icons.chevron_right, color: Colors.white),
        ]),
      ),
    ),
  );
}

class _LastTicketBar extends StatelessWidget {
  final AgentTicket ticket;
  final VoidCallback onTap;
  const _LastTicketBar({required this.ticket, required this.onTap});
  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: onTap,
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      decoration: BoxDecoration(
        color: const Color(0xFFF6FAEC),
        border: Border.all(color: const Color(0xFFDEE8CB)),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(children: [
        StatusPill(ticket),
        const SizedBox(width: 12),
        Expanded(child: Text('#${ticket.id} — ${ticket.title}', overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13, color: Color(0xFF44503F)))),
        Text([ticketDate(ticket.date), ticket.technician].where((x) => x.isNotEmpty).join(' · '),
            style: const TextStyle(fontSize: 12, color: Color(0xFF6B7768))),
      ]),
    ),
  );
}
