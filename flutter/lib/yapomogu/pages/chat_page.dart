import 'dart:typed_data';

import 'package:flutter/material.dart';
import '../theme.dart';
import 'package:get/get.dart';
import '../agent_controller.dart';
import '../bridge_client.dart';
import '../screenshot.dart';

class ChatPage extends StatefulWidget {
  const ChatPage({super.key});
  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  final _inputCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  bool _capturing = false;

  @override
  void dispose() {
    _inputCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _scrollDown() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.animateTo(_scrollCtrl.position.maxScrollExtent,
            duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
      }
    });
  }

  Future<void> _send(AgentController ctrl) async {
    final text = _inputCtrl.text.trim();
    if (text.isEmpty) return;
    _inputCtrl.clear();
    await ctrl.sendMessage(text);
    _scrollDown();
  }

  Future<void> _screenshot(AgentController ctrl) async {
    setState(() => _capturing = true);
    Uint8List? png;
    try {
      png = await captureScreenWithoutAgent();
    } finally {
      if (mounted) setState(() => _capturing = false);
    }
    if (!mounted) return;
    if (png == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Не удалось сделать снимок экрана')));
      return;
    }
    final shot = png;
    final send = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Отправить снимок экрана?', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        content: SizedBox(
          width: 460,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Снимок увидят только сотрудники IT-отдела. Он попадёт в чат и в заявку.',
                style: TextStyle(fontSize: 12.5, color: Color(0xFF5C685A))),
            const SizedBox(height: 12),
            ClipRRect(borderRadius: BorderRadius.circular(8),
                child: Image.memory(shot, height: 240, fit: BoxFit.contain)),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(backgroundColor: YpColors.lime, foregroundColor: YpColors.onLime),
            child: const Text('Отправить'),
          ),
        ],
      ),
    );
    if (send == true) {
      await ctrl.sendScreenshot(shot);
      _scrollDown();
    }
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = Get.find<AgentController>();
    return Column(children: [
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 16),
        decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: Color(0xFFDEE8CB))), color: Colors.white),
        child: const Row(children: [
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Чат с IT-отделом', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: Color(0xFF1B2B1F))),
            SizedBox(height: 2),
            Text('Опишите проблему — техник ответит здесь', style: TextStyle(fontSize: 12, color: Color(0xFF5C685A))),
          ])),
        ]),
      ),
      _CurrentTicketStrip(ctrl: ctrl),
      Expanded(
        child: Obx(() {
          final msgs = ctrl.messages.toList();
          _scrollDown();
          return ListView.builder(
            controller: _scrollCtrl,
            padding: const EdgeInsets.all(16),
            itemCount: msgs.length,
            itemBuilder: (ctx, i) {
              final m = msgs[i];
              switch (m.kind) {
                case ChatKind.note:
                  return _Note(msg: m);
                case ChatKind.solve:
                  return _SolveCard(ticket: m.ticket!);
                case ChatKind.rate:
                  return RateCard(ticket: m.ticket!);
                case ChatKind.text:
                  return _MessageBubble(msg: m);
              }
            },
          );
        }),
      ),
      Container(
        padding: const EdgeInsets.all(12),
        decoration: const BoxDecoration(border: Border(top: BorderSide(color: Color(0xFFDEE8CB)))),
        child: Row(children: [
          Tooltip(
            message: 'Отправить снимок экрана',
            child: OutlinedButton(
              onPressed: _capturing ? null : () => _screenshot(ctrl),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(44, 44),
                padding: EdgeInsets.zero,
                side: const BorderSide(color: Color(0xFFCCD8B8)),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              ),
              child: _capturing
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.photo_camera_outlined, size: 20, color: Color(0xFF44503F)),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: _inputCtrl,
              decoration: InputDecoration(
                hintText: 'Введите сообщение...',
                contentPadding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: const BorderSide(color: Color(0xFFCCD8B8))),
                focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: const BorderSide(color: Color(0xFF107031), width: 1.5)),
              ),
              onSubmitted: (_) => _send(ctrl),
            ),
          ),
          const SizedBox(width: 8),
          ElevatedButton(
            onPressed: () => _send(ctrl),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF107031),
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
            child: const Text('Отправить', style: TextStyle(fontSize: 13, color: Colors.white)),
          ),
        ]),
      ),
    ]);
  }
}

const kCurrentTicketStripBg = Color(0xFFF3FBE3);

/// «Пишете в заявку #N · Новая заявка» (variant A): which ticket the next message joins.
class _CurrentTicketStrip extends StatelessWidget {
  final AgentController ctrl;
  const _CurrentTicketStrip({required this.ctrl});

  Future<void> _confirm(BuildContext context, CurrentTicket t) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Начать новую заявку?', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        content: Text(
            'Заявка #${t.id} останется у техника, его ответы по ней придут сюда же. '
            'Следующее сообщение начнёт новую заявку — пишите так, если у вас другая проблема.',
            style: const TextStyle(fontSize: 13, color: Color(0xFF44503F))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(backgroundColor: YpColors.lime, foregroundColor: YpColors.onLime),
            child: const Text('Новая заявка'),
          ),
        ],
      ),
    );
    if (ok == true) await ctrl.startNewTicket();
  }

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final t = ctrl.currentTicket.value;
      if (t == null) return const SizedBox.shrink();
      final busy = ctrl.startingNewTicket.value;
      return Container(
        padding: const EdgeInsets.fromLTRB(22, 6, 12, 6),
        decoration: const BoxDecoration(
            color: kCurrentTicketStripBg, border: Border(bottom: BorderSide(color: Color(0xFFB9DD7A)))),
        child: Row(children: [
          const Icon(Icons.assignment_outlined, size: 16, color: YpColors.onLime),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Пишете в заявку #${t.id}${t.title.isEmpty ? '' : ' · «${t.title}»'}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13, color: YpColors.onLime, fontWeight: FontWeight.w600),
            ),
          ),
          const SizedBox(width: 8),
          TextButton.icon(
            onPressed: busy ? null : () => _confirm(context, t),
            icon: const Icon(Icons.add, size: 16),
            label: const Text('Новая заявка', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
            style: TextButton.styleFrom(foregroundColor: YpColors.green),
          ),
        ]),
      );
    });
  }
}

class _MessageBubble extends StatelessWidget {
  final ChatMessage msg;
  const _MessageBubble({required this.msg});
  @override
  Widget build(BuildContext context) {
    final isIn = msg.isOutgoing; // incoming TO agent = from technician
    final bubbleAlign = isIn ? Alignment.centerLeft : Alignment.centerRight;
    final failed = !isIn && msg.sendState == SendState.failed;
    final bubble = Container(
        margin: EdgeInsets.only(bottom: failed ? 2 : 10),
        constraints: const BoxConstraints(maxWidth: 420),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: isIn ? const Color(0xFFF3FBE3) : const Color(0xFF107031),
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(12), topRight: const Radius.circular(12),
            bottomLeft: isIn ? Radius.zero : const Radius.circular(12),
            bottomRight: isIn ? const Radius.circular(12) : Radius.zero,
          ),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (msg.image != null) ...[
            ClipRRect(borderRadius: BorderRadius.circular(6), child: Image.memory(msg.image!, width: 220, fit: BoxFit.cover)),
            const SizedBox(height: 6),
          ],
          Text(msg.content, style: TextStyle(fontSize: 13, color: isIn ? const Color(0xFF1B2B1F) : Colors.white, height: 1.45)),
          const SizedBox(height: 4),
          Text(_footer, style: TextStyle(fontSize: 11, color: isIn ? YpColors.muted : Colors.white70)),
        ]),
      );
    if (!failed) return Align(alignment: bubbleAlign, child: bubble);
    // Task 41: a message that did not go keeps its text and says so, with «Повторить».
    return Align(
      alignment: bubbleAlign,
      child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
        Opacity(opacity: .6, child: bubble),
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.error_outline, size: 15, color: Color(0xFFB91C1C)),
            const SizedBox(width: 4),
            const Text('Не отправлено', style: TextStyle(fontSize: 12, color: Color(0xFFB91C1C), fontWeight: FontWeight.w600)),
            const SizedBox(width: 6),
            TextButton(
              onPressed: () => Get.find<AgentController>().retryMessage(msg),
              style: TextButton.styleFrom(
                  foregroundColor: YpColors.green, padding: const EdgeInsets.symmetric(horizontal: 8), minimumSize: const Size(0, 28)),
              child: const Text('Повторить', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
            ),
          ]),
        ),
      ]),
    );
  }

  String get _footer => switch (msg.sendState) {
        SendState.sending => '${msg.time} · отправляется…',
        _ => msg.time,
      };
}

/// Background, border and text of a status note. The text is dark on the pale chip: the owner could
/// hardly read the old green-on-green (contrast is checked in the tests, ≥ 7:1).
(Color, Color, Color) notePalette(NoteTone tone) => switch (tone) {
      NoteTone.good => (const Color(0xFFF0FDF4), const Color(0xFF86EFAC), const Color(0xFF14532D)),
      NoteTone.muted => (const Color(0xFFF6FAEC), const Color(0xFFCCD8B8), const Color(0xFF2F3A2C)),
      NoteTone.info => (const Color(0xFFF3FBE3), const Color(0xFFB9DD7A), YpColors.onLime),
    };

class _Note extends StatelessWidget {
  final ChatMessage msg;
  const _Note({required this.msg});
  @override
  Widget build(BuildContext context) {
    final (bg, border, fg) = notePalette(msg.tone);
    return Center(
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 6),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(color: bg, border: Border.all(color: border), borderRadius: BorderRadius.circular(8)),
        child: Text(msg.content, textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, height: 1.35, fontWeight: FontWeight.w600, color: fg)),
      ),
    );
  }
}

class _SolveCard extends StatefulWidget {
  final AgentTicket ticket;
  const _SolveCard({required this.ticket});
  @override
  State<_SolveCard> createState() => _SolveCardState();
}

class _SolveCardState extends State<_SolveCard> {
  bool _busy = false;

  Future<void> _answer(bool accepted) async {
    setState(() => _busy = true);
    await Get.find<AgentController>().answerSolution(widget.ticket, accepted: accepted);
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.ticket;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFF0FDF4),
        border: Border.all(color: const Color(0xFFBBF7D0), width: 1.5),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Проблема решена?', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
        const SizedBox(height: 3),
        Text('${t.technician.isEmpty ? 'Техник' : t.technician} закрыл заявку «${t.title}». Подтвердите или напишите, что осталось.',
            style: const TextStyle(fontSize: 12.5, color: Color(0xFF44503F))),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: ElevatedButton(
            onPressed: _busy ? null : () => _answer(true),
            style: ElevatedButton.styleFrom(backgroundColor: YpColors.lime, foregroundColor: YpColors.onLime),
            child: const Text('Да, всё работает'),
          )),
          const SizedBox(width: 8),
          Expanded(child: OutlinedButton(
            onPressed: _busy ? null : () => _answer(false),
            style: OutlinedButton.styleFrom(foregroundColor: const Color(0xFFDC2626), side: const BorderSide(color: Color(0xFFFECACA))),
            child: const Text('Нет, проблема осталась'),
          )),
        ]),
      ]),
    );
  }
}

const _rateLabels = ['', 'Плохо', 'Так себе', 'Нормально', 'Хорошо', 'Отлично'];

/// 1–5 stars and an optional comment; used in the chat and from «Мои заявки».
class RateCard extends StatefulWidget {
  final AgentTicket ticket;
  final VoidCallback? onDone;
  const RateCard({super.key, required this.ticket, this.onDone});
  @override
  State<RateCard> createState() => _RateCardState();
}

class _RateCardState extends State<RateCard> {
  int _value = 0;
  bool _busy = false;
  final _comment = TextEditingController();

  @override
  void dispose() {
    _comment.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    setState(() => _busy = true);
    final ok = await Get.find<AgentController>().rateTicket(widget.ticket, _value, comment: _comment.text);
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) widget.onDone?.call();
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.ticket;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFFFFBEB),
        border: Border.all(color: const Color(0xFFFDE68A), width: 1.5),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Оцените, пожалуйста, работу', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
        const SizedBox(height: 3),
        Text('Заявка #${t.id}${t.technician.isEmpty ? '' : ' · ${t.technician}'}',
            style: const TextStyle(fontSize: 12.5, color: Color(0xFF44503F))),
        const SizedBox(height: 10),
        Row(children: [
          for (var i = 1; i <= 5; i++)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: Semantics(
                label: '$i из 5',
                button: true,
                child: InkWell(
                  borderRadius: BorderRadius.circular(9),
                  onTap: _busy ? null : () => setState(() => _value = i),
                  child: Container(
                    width: 42, height: 42,
                    decoration: BoxDecoration(
                      color: i <= _value ? const Color(0xFFFEF3C7) : Colors.white,
                      border: Border.all(color: i <= _value ? const Color(0xFFF59E0B) : const Color(0xFFFDE68A), width: 1.5),
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: Icon(Icons.star_rounded, color: i <= _value ? const Color(0xFFF59E0B) : const Color(0xFFCCD8B8)),
                  ),
                ),
              ),
            ),
          Text(_rateLabels[_value], style: const TextStyle(fontSize: 12, color: Color(0xFF92400E))),
        ]),
        const SizedBox(height: 10),
        TextField(
          controller: _comment,
          maxLines: 2,
          decoration: InputDecoration(
            hintText: 'Комментарий, если хотите (необязательно)',
            isDense: true,
            filled: true,
            fillColor: Colors.white,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(7), borderSide: const BorderSide(color: Color(0xFFDEE8CB))),
          ),
          style: const TextStyle(fontSize: 13),
        ),
        const SizedBox(height: 10),
        Row(children: [
          ElevatedButton(
            onPressed: _value == 0 || _busy ? null : _send,
            style: ElevatedButton.styleFrom(backgroundColor: YpColors.lime, foregroundColor: YpColors.onLime),
            child: const Text('Отправить оценку'),
          ),
          const SizedBox(width: 8),
          if (widget.onDone == null)
            TextButton(onPressed: _busy ? null : () => Get.find<AgentController>().postponeRating(t), child: const Text('Позже')),
        ]),
      ]),
    );
  }
}
