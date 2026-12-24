import 'package:flutter/material.dart';
import '../theme.dart';
import 'package:get/get.dart';
import '../agent_controller.dart';
import 'setup_page.dart';
import 'home_page.dart';
import 'consent.dart';
import 'chat_page.dart';
import 'package:window_manager/window_manager.dart';
import 'contact_prompt.dart';

class YapomoguRootPage extends StatelessWidget {
  const YapomoguRootPage({super.key});

  @override
  Widget build(BuildContext context) {
    final ctrl = Get.find<AgentController>();
    return YpTheme(
      child: Stack(children: [
        Positioned.fill(child: Obx(() {
          switch (ctrl.step.value) {
            case SetupStep.confirmed:
              return const AgentHomePage();
            case SetupStep.rejected:
              return const _RejectedPage();
            case SetupStep.waiting when ctrl.waitingChatOpen.value:
              return const _WaitingChatPage();
            default:
              return const SetupPage();
          }
        })),
        // Task 42: «Как к вам обращаться?» once for a PC connected without a name (GPO).
        Positioned.fill(child: ContactGate(ctrl: ctrl)),
        // A new consent text for a registered PC (task 33): over every screen, until accepted.
        Positioned.fill(child: ConsentGate(ctrl: ctrl)),
      ]),
    );
  }
}

/// «Написать в IT прямо сейчас» (task 41): the real chat while the PC waits for confirmation. The status
/// is still polled, so confirmation switches to the home page by itself.
class _WaitingChatPage extends StatefulWidget {
  const _WaitingChatPage();
  @override
  State<_WaitingChatPage> createState() => _WaitingChatPageState();
}

class _WaitingChatPageState extends State<_WaitingChatPage> with WindowListener {
  final _ctrl = Get.find<AgentController>();

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    windowManager.isFocused().then((f) {
      if (mounted) _ctrl.setChatVisible(f);
    }).catchError((_) {});
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    _ctrl.setChatVisible(false);
    super.dispose();
  }

  @override
  void onWindowFocus() => _ctrl.setChatVisible(true);
  @override
  void onWindowBlur() => _ctrl.setChatVisible(false);
  @override
  void onWindowMinimize() => _ctrl.setChatVisible(false);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      body: Column(children: [
        Container(
          padding: const EdgeInsets.fromLTRB(8, 8, 18, 8),
          decoration: const BoxDecoration(
              color: YpColors.surface, border: Border(bottom: BorderSide(color: YpColors.border))),
          child: Row(children: [
            TextButton.icon(
              onPressed: _ctrl.closeWaitingChat,
              icon: const Icon(Icons.arrow_back, size: 18),
              label: const Text('Назад'),
              style: TextButton.styleFrom(foregroundColor: YpColors.body),
            ),
            const SizedBox(width: 8),
            const Expanded(
              child: Text('Компьютер ещё ждёт подтверждения техника. Писать уже можно — по сообщению создастся заявка.',
                  style: TextStyle(fontSize: 12, color: YpColors.muted)),
            ),
          ]),
        ),
        const Expanded(child: ChatPage()),
      ]),
    );
  }
}

/// A technician rejected the PC (task 41): not a dead end — the hotline, «Попробовать снова» (back to
/// the INN), and the agent keeps checking the status in case the technician made a mistake.
class _RejectedPage extends StatelessWidget {
  const _RejectedPage();
  @override
  Widget build(BuildContext context) {
    final ctrl = Get.find<AgentController>();
    return Scaffold(
      backgroundColor: const Color(0xFFF6FAEC),
      body: Center(
        child: Container(
          width: 380,
          padding: const EdgeInsets.all(32),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(14),
            boxShadow: [BoxShadow(color: Colors.black.withOpacity(.08), blurRadius: 24, offset: const Offset(0, 4))],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.block, size: 48, color: Color(0xFFDC2626)),
              const SizedBox(height: 16),
              const Text('Компьютер не подключён', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              const Text(
                  'Техник отклонил подключение этого компьютера. Если это ошибка — позвоните нам '
                  'или проверьте ИНН и данные и отправьте их ещё раз.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, color: Color(0xFF5C685A), height: 1.4)),
              Obx(() => ctrl.error.value.isEmpty
                  ? const SizedBox.shrink()
                  : Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Text(ctrl.error.value,
                          textAlign: TextAlign.center, style: const TextStyle(fontSize: 12, color: Color(0xFFDC2626))),
                    )),
              const SizedBox(height: 18),
              const Text('Горячая линия', style: TextStyle(fontSize: 12, color: YpColors.muted)),
              const SizedBox(height: 4),
              const SelectableText(kYpHotlinePhone,
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: YpColors.text)),
              const SizedBox(height: 20),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: ctrl.retryAfterRejection,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: YpColors.lime,
                    foregroundColor: YpColors.onLime,
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(vertical: 13),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  child: const Text('Попробовать снова', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                ),
              ),
              const SizedBox(height: 10),
              const Text('Если техник передумает, этот экран сменится сам.',
                  textAlign: TextAlign.center, style: TextStyle(fontSize: 11.5, color: YpColors.muted)),
            ],
          ),
        ),
      ),
    );
  }
}
