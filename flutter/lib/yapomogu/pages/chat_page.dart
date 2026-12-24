import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../theme.dart';
import 'package:get/get.dart';
import '../agent_controller.dart';
import '../bridge_client.dart';
import '../clipboard_image.dart';
import '../screenshot.dart';
import 'tickets_page.dart' show HistoryView;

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

  /// A quick reply under an assistant question is sent like typed text.
  Future<void> _reply(AgentController ctrl, String option) async {
    await ctrl.sendMessage(option);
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
    await _confirmAndSend(ctrl, png);
  }

  /// Ctrl+V: a picture from the clipboard goes like a screenshot (after the same question); text is
  /// pasted by the field itself.
  KeyEventResult _onKey(AgentController ctrl, KeyEvent e) {
    final v = e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.keyV &&
        HardwareKeyboard.instance.isControlPressed;
    if (!v || _pasting) return KeyEventResult.ignored;
    _pasteImage(ctrl);
    return KeyEventResult.ignored; // text still reaches the field; a picture-only clipboard pastes nothing
  }

  bool _pasting = false;

  Future<void> _pasteImage(AgentController ctrl) async {
    _pasting = true;
    try {
      final png = await pastedImage();
      if (png != null && mounted) await _confirmAndSend(ctrl, png, title: 'Отправить картинку?');
    } finally {
      _pasting = false;
    }
  }

  Future<void> _confirmAndSend(AgentController ctrl, Uint8List shot, {String title = 'Отправить снимок экрана?'}) async {
    final send = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        content: SizedBox(
          width: 460,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Снимок увидят только сотрудники IT-отдела.',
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
        padding: const EdgeInsets.fromLTRB(22, 12, 22, 0),
        decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: Color(0xFFDEE8CB))), color: Colors.white),
        child: Obx(() => Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          _TabLabel('Чат', active: !ctrl.showHistory.value, onTap: () => ctrl.showHistory.value = false),
          const SizedBox(width: 6),
          _TabLabel('История', active: ctrl.showHistory.value, onTap: () => ctrl.showHistory.value = true),
          const Spacer(),
          if (!ctrl.showHistory.value)
            const Padding(
              padding: EdgeInsets.only(bottom: 12),
              child: Text('Опишите проблему — техник ответит здесь', style: TextStyle(fontSize: 12, color: Color(0xFF5C685A))),
            ),
        ])),
      ),
      Expanded(child: Obx(() => ctrl.showHistory.value ? const HistoryView() : _chat(ctrl))),
    ]);
  }

  Widget _chat(AgentController ctrl) {
    return Column(children: [
      _QuestionStrip(ctrl: ctrl),
      Expanded(
        child: Obx(() {
          final msgs = ctrl.messages.toList();
          // Quick replies only under the newest assistant question, and only until the client answered.
          final lastAssistant = msgs.lastIndexWhere((m) => m.assistant);
          final answered = lastAssistant >= 0 && msgs.skip(lastAssistant + 1).any((m) => !m.isOutgoing);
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
                  if (m.assistant) {
                    return AssistantBubble(msg: m,
                        onOption: i == lastAssistant && !answered ? (o) => _reply(ctrl, o) : null);
                  }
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
            child: Focus(
              canRequestFocus: false,
              skipTraversal: true,
              onKeyEvent: (_, e) => _onKey(ctrl, e),
              child: TextField(
              controller: _inputCtrl,
              decoration: InputDecoration(
                hintText: 'Введите сообщение или вставьте картинку (Ctrl+V)...',
                contentPadding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: const BorderSide(color: Color(0xFFCCD8B8))),
                focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: const BorderSide(color: Color(0xFF107031), width: 1.5)),
              ),
              onSubmitted: (_) => _send(ctrl),
            ),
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

class _TabLabel extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;
  const _TabLabel(this.label, {required this.active, required this.onTap});
  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.fromLTRB(10, 6, 10, 10),
          decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: active ? YpColors.green : Colors.transparent, width: 2.5))),
          child: Text(label,
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: active ? YpColors.green : YpColors.muted)),
        ),
      );
}

/// What happens with the client's question, in plain words (task 43; replaces «Пишете в заявку #N»).
/// «Другой вопрос» — the client has a new, unrelated problem while this one is still open.
class _QuestionStrip extends StatelessWidget {
  final AgentController ctrl;
  const _QuestionStrip({required this.ctrl});

  Future<void> _confirm(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('У вас другой вопрос?', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        content: const Text(
            'Чат очистится для нового вопроса. Прежний остаётся у техника, его ответы придут сюда же, '
            'а переписка — во вкладке «История».',
            style: TextStyle(fontSize: 13, color: Color(0xFF44503F))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(backgroundColor: YpColors.lime, foregroundColor: YpColors.onLime),
            child: const Text('Новый вопрос'),
          ),
        ],
      ),
    );
    if (ok == true) await ctrl.startNewTicket();
  }

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final t = ctrl.chatTicket.value;
      final text = t != null ? questionStatus(t) : (ctrl.chatDraft.value ? 'Передаём ваш вопрос в IT-отдел…' : '');
      if (text.isEmpty) return const SizedBox.shrink();
      final canSplit = t != null && t.status < 5 && !ctrl.startingNewTicket.value;
      return Container(
        padding: const EdgeInsets.fromLTRB(22, 6, 12, 6),
        decoration: const BoxDecoration(
            color: kCurrentTicketStripBg, border: Border(bottom: BorderSide(color: Color(0xFFB9DD7A)))),
        child: Row(children: [
          const Icon(Icons.support_agent, size: 16, color: YpColors.onLime),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13, color: YpColors.onLime, fontWeight: FontWeight.w600)),
          ),
          if (t != null && t.status < 5)
            TextButton(
              onPressed: canSplit ? () => _confirm(context) : null,
              style: TextButton.styleFrom(foregroundColor: YpColors.green),
              child: const Text('Другой вопрос', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
            ),
        ]),
      );
    });
  }
}

/// Colours of an assistant question: pale blue, apart from the technician's green.
const kAssistantBg = Color(0xFFEEF4FF);
const kAssistantBorder = Color(0xFFC7D7F5);
const kAssistantText = Color(0xFF1E3A6E);

/// A question of the intake assistant (later an AI) with quick replies; [onOption] null — already answered.
class AssistantBubble extends StatelessWidget {
  final ChatMessage msg;
  final void Function(String option)? onOption;
  const AssistantBubble({super.key, required this.msg, this.onOption});
  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        constraints: const BoxConstraints(maxWidth: 440),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: kAssistantBg,
          border: Border.all(color: kAssistantBorder),
          borderRadius: const BorderRadius.only(topLeft: Radius.circular(12), topRight: Radius.circular(12),
              bottomRight: Radius.circular(12)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Помощник', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: kAssistantText)),
          const SizedBox(height: 3),
          Text(msg.content, style: const TextStyle(fontSize: 13, color: Color(0xFF1B2B1F), height: 1.45)),
          if (msg.options.isNotEmpty && onOption != null) ...[
            const SizedBox(height: 8),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final o in msg.options)
                OutlinedButton(
                  onPressed: () => onOption!(o),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: YpColors.green,
                    backgroundColor: Colors.white,
                    side: const BorderSide(color: YpColors.green),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    minimumSize: const Size(0, 32),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                  ),
                  child: Text(o, style: const TextStyle(fontSize: 12.5)),
                ),
            ]),
          ],
          if (msg.time.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(msg.time, style: const TextStyle(fontSize: 11, color: YpColors.muted)),
          ],
        ]),
      ),
    );
  }
}

class _MessageBubble extends StatelessWidget {
  final ChatMessage msg;
  const _MessageBubble({required this.msg});
  @override
  Widget build(BuildContext context) => MessageBubble(msg: msg);
}

/// A client or technician message; also used in «История».
class MessageBubble extends StatelessWidget {
  final ChatMessage msg;
  const MessageBubble({super.key, required this.msg});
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
          if (msg.context.isNotEmpty) ...[
            Text(msg.context, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: YpColors.muted)),
            const SizedBox(height: 3),
          ],
          if (msg.screenshot && msg.image == null) ...[
            Icon(Icons.image_outlined, size: 18, color: isIn ? YpColors.muted : Colors.white70),
            const SizedBox(height: 2),
          ],
          if (msg.image != null) ...[
            ClipRRect(borderRadius: BorderRadius.circular(6), child: Image.memory(msg.image!, width: 220, fit: BoxFit.cover)),
            const SizedBox(height: 6),
          ],
          Text(msg.content, style: TextStyle(fontSize: 13, color: isIn ? const Color(0xFF1B2B1F) : Colors.white, height: 1.45)),
          if (_footer.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(_footer, style: TextStyle(fontSize: 11, color: isIn ? YpColors.muted : Colors.white70)),
          ],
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
  Widget build(BuildContext context) => NoteChip(msg: msg);
}

/// A centred status line; also used in «История».
class NoteChip extends StatelessWidget {
  final ChatMessage msg;
  const NoteChip({super.key, required this.msg});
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

class _SolveCard extends SolveCard {
  const _SolveCard({required super.ticket});
}

/// «Проблема решена?» — in the chat and in «История».
class SolveCard extends StatefulWidget {
  final AgentTicket ticket;
  const SolveCard({super.key, required this.ticket});
  @override
  State<SolveCard> createState() => _SolveCardState();
}

class _SolveCardState extends State<SolveCard> {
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
        Text('${t.technician.isEmpty ? 'Техник' : t.technician} · «${t.title}». Подтвердите, что всё работает, или ответьте «Нет».',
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

/// 1–5 stars and an optional comment; used in the chat and in «История».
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
        Text('«${t.title}»${t.technician.isEmpty ? '' : ' · ${t.technician}'}',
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
