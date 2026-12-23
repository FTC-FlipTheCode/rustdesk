import 'package:flutter/material.dart';
import '../theme.dart';
import 'package:get/get.dart';
import '../agent_controller.dart';
import '../bridge_client.dart';
import 'chat_page.dart' show AssistantBubble, MessageBubble, NoteChip, RateCard, SolveCard;

/// «История» in the chat tab (task 43): every question of this computer (GLPI tickets, also ones a
/// technician made by phone) and, opened, its whole conversation. An open one can be continued in the chat.
class HistoryView extends StatefulWidget {
  const HistoryView({super.key});
  @override
  State<HistoryView> createState() => _HistoryViewState();
}

class _HistoryViewState extends State<HistoryView> {
  AgentTicket? _open;

  @override
  void initState() {
    super.initState();
    Get.find<AgentController>().loadTickets();
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = Get.find<AgentController>();
    final open = _open;
    if (open != null) {
      // The list may have a newer copy of this ticket (status, rating).
      return Obx(() => TicketThread(
            ticket: ctrl.tickets.firstWhereOrNull((t) => t.id == open.id) ?? open,
            onBack: () => setState(() => _open = null),
          ));
    }
    return Obx(() {
      final all = ctrl.tickets.toList();
      final open = all.where((t) => t.isOpen).toList();
      final closed = all.where((t) => !t.isOpen).toList();
      return ListView(padding: const EdgeInsets.fromLTRB(20, 14, 20, 20), children: [
        Row(children: [
          const Expanded(
              child: Text('Ваши вопросы в IT-отдел — нажмите, чтобы посмотреть переписку',
                  style: TextStyle(fontSize: 12.5, color: YpColors.muted))),
          TextButton.icon(
            onPressed: ctrl.ticketsLoading.value ? null : () => ctrl.loadTickets(refresh: true),
            icon: const Icon(Icons.refresh, size: 16),
            label: Text(ctrl.ticketsLoading.value ? 'Обновляем…' : 'Обновить', style: const TextStyle(fontSize: 12)),
          ),
        ]),
        const SizedBox(height: 8),
        if (ctrl.ticketsError.value.isNotEmpty)
          _empty(ctrl.ticketsError.value)
        else if (all.isEmpty && !ctrl.ticketsLoading.value)
          _empty('Пока пусто. Напишите в чат, что случилось, — вопрос появится здесь.')
        else ...[
          ...open.map((t) => _HistoryRow(ticket: t, onTap: () => setState(() => _open = t))),
          if (closed.isNotEmpty) ...[
            const Padding(
              padding: EdgeInsets.fromLTRB(2, 12, 0, 6),
              child: Text('Решённые', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: YpColors.muted)),
            ),
            ...closed.map((t) => _HistoryRow(ticket: t, onTap: () => setState(() => _open = t))),
          ],
        ],
      ]);
    });
  }

  Widget _empty(String text) => Padding(
        padding: const EdgeInsets.all(40),
        child: Text(text, textAlign: TextAlign.center, style: const TextStyle(fontSize: 14, color: YpColors.muted, height: 1.6)),
      );
}

class _HistoryRow extends StatelessWidget {
  final AgentTicket ticket;
  final VoidCallback onTap;
  const _HistoryRow({required this.ticket, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final t = ticket;
    final meta = [ticketDate(t.date), t.technician].where((x) => x.isNotEmpty).join(' · ');
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: t.awaitsConfirmation ? const Color(0xFFF0FDF4) : Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(color: t.awaitsConfirmation ? const Color(0xFF86EFAC) : const Color(0xFFDEE8CB), width: 1.5),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(children: [
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(t.title.isEmpty ? 'Вопрос №${t.id}' : t.title,
                    maxLines: 2, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                if (meta.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(meta, style: const TextStyle(fontSize: 12, color: Color(0xFF5C685A))),
                ],
              ])),
              const SizedBox(width: 10),
              if (!t.isOpen && t.rating != null)
                Text('★' * t.rating! + '☆' * (5 - t.rating!), style: const TextStyle(fontSize: 15, color: Color(0xFFF59E0B)))
              else if (!t.isOpen)
                const Text('Оцените', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Color(0xFF92400E)))
              else
                StatusPill(t),
              const SizedBox(width: 4),
              const Icon(Icons.chevron_right, color: YpColors.muted),
            ]),
          ),
        ),
      ),
    );
  }
}

/// One question's whole conversation, older pages on demand; below it what can be done with it.
class TicketThread extends StatefulWidget {
  final AgentTicket ticket;
  final VoidCallback onBack;
  const TicketThread({super.key, required this.ticket, required this.onBack});
  @override
  State<TicketThread> createState() => _TicketThreadState();
}

class _TicketThreadState extends State<TicketThread> {
  final List<AgentMessage> _messages = [];
  bool _more = false;
  bool _loading = true;
  bool _failed = false;
  bool _continuing = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool older = false}) async {
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final page = await Get.find<AgentController>()
          .ticketHistory(widget.ticket.id, before: older && _messages.isNotEmpty ? _messages.first.id : null);
      if (!mounted) return;
      setState(() {
        if (older) {
          _messages.insertAll(0, page.messages);
        } else {
          _messages
            ..clear()
            ..addAll(page.messages);
        }
        _more = page.more;
      });
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _continue() async {
    setState(() => _continuing = true);
    final error = await Get.find<AgentController>().continueTicket(widget.ticket);
    if (!mounted) return;
    setState(() => _continuing = false);
    if (error != null) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error)));
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.ticket;
    final ctrl = Get.find<AgentController>();
    final isChat = ctrl.chatTicket.value?.id == t.id;
    return Column(children: [
      Container(
        padding: const EdgeInsets.fromLTRB(8, 6, 16, 6),
        decoration: const BoxDecoration(color: Colors.white, border: Border(bottom: BorderSide(color: Color(0xFFDEE8CB)))),
        child: Row(children: [
          IconButton(onPressed: widget.onBack, icon: const Icon(Icons.arrow_back, size: 20), tooltip: 'К списку'),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(t.title.isEmpty ? 'Вопрос №${t.id}' : t.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
            Text(['№${t.id}', ticketDate(t.date), t.technician].where((x) => x.isNotEmpty).join(' · '),
                style: const TextStyle(fontSize: 11.5, color: YpColors.muted)),
          ])),
          if (t.isOpen && !t.awaitsConfirmation) StatusPill(t),
        ]),
      ),
      Expanded(
        child: ListView(padding: const EdgeInsets.all(16), children: [
          if (_more)
            Center(child: TextButton(onPressed: _loading ? null : () => _load(older: true), child: const Text('Показать раньше'))),
          if (_failed)
            Center(child: TextButton(onPressed: _load, child: const Text('Не удалось загрузить. Повторить'))),
          if (!_loading && !_failed && _messages.isEmpty)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Text('Переписки по этому вопросу нет: его завели по телефону или до обновления агента.',
                  textAlign: TextAlign.center, style: TextStyle(fontSize: 13, color: YpColors.muted)),
            ),
          for (final m in _messages) _entry(m),
          if (_loading && _messages.isEmpty) const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator())),
          if (t.awaitsConfirmation) SolveCard(ticket: t),
          if (!t.isOpen && t.rating == null) RateCard(ticket: t, onDone: () {}),
        ]),
      ),
      if (t.isOpen && !t.awaitsConfirmation)
        Container(
          padding: const EdgeInsets.all(12),
          decoration: const BoxDecoration(border: Border(top: BorderSide(color: Color(0xFFDEE8CB)))),
          child: Row(children: [
            Expanded(
              child: Text(isChat ? 'Это ваш текущий вопрос — пишите о нём в чате.' : 'Хотите дописать по этому вопросу?',
                  style: const TextStyle(fontSize: 12.5, color: Color(0xFF44503F))),
            ),
            ElevatedButton(
              onPressed: _continuing
                  ? null
                  : isChat
                      ? () => ctrl.showHistory.value = false
                      : _continue,
              style: ElevatedButton.styleFrom(backgroundColor: YpColors.lime, foregroundColor: YpColors.onLime),
              child: Text(isChat ? 'Открыть чат' : 'Продолжить в чате'),
            ),
          ]),
        ),
    ]);
  }

  Widget _entry(AgentMessage m) {
    final msg = ChatMessage.fromBridge(m, time: chatTime(m.localTime));
    if (msg.kind == ChatKind.note) return NoteChip(msg: msg);
    if (msg.assistant) return AssistantBubble(msg: msg);
    return MessageBubble(msg: msg);
  }
}

/// Colours of a status pill by GLPI status.
(Color, Color) statusColors(int status) => switch (status) {
      1 => (const Color(0xFFE9F7C8), const Color(0xFF0B3B1A)), // new
      2 || 3 => (const Color(0xFFE3EEFF), const Color(0xFF1E40AF)), // in progress
      4 => (const Color(0xFFFFEDD5), const Color(0xFF9A3412)), // waiting for the client
      5 => (const Color(0xFFFFF4D6), const Color(0xFF7A4B00)), // solved: the client confirms
      _ => (const Color(0xFFEEF1EA), const Color(0xFF44503F)), // closed
    };

class StatusPill extends StatelessWidget {
  final AgentTicket ticket;
  const StatusPill(this.ticket, {super.key});
  @override
  Widget build(BuildContext context) {
    final (bg, fg) = statusColors(ticket.status);
    final label = ticket.awaitsConfirmation ? 'Решена — подтвердите' : ticket.statusLabel;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(99)),
      child: Text(label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: fg)),
    );
  }
}

String ticketDate(String raw) {
  final d = DateTime.tryParse(raw.replaceFirst(' ', 'T'));
  if (d == null) return '';
  const months = ['янв', 'фев', 'мар', 'апр', 'мая', 'июн', 'июл', 'авг', 'сен', 'окт', 'ноя', 'дек'];
  return '${d.day} ${months[d.month - 1]}, ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
}

