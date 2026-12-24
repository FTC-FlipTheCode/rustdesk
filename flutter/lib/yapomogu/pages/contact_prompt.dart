import 'package:flutter/material.dart';
import 'package:get/get.dart';
import '../agent_controller.dart';
import '../phone_format.dart';
import '../theme.dart';

/// Task 42: a PC connected by the branch's GPO key has nobody's name on it. Once, over the home screen,
/// the employee may say who they are; «Позже» closes it for good (the technicians see «Контакт не указан»).
/// Waits while the consent dialog (task 33) is open: consent comes first.
class ContactGate extends StatelessWidget {
  final AgentController ctrl;
  const ContactGate({super.key, required this.ctrl});

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      if (!ctrl.askContact || ctrl.consentToAccept.value != null) return const SizedBox.shrink();
      return Stack(children: [
        const ModalBarrier(dismissible: false, color: Color(0x8A1B2B1F)),
        Center(child: ContactPrompt(ctrl: ctrl)),
      ]);
    });
  }
}

class ContactPrompt extends StatefulWidget {
  final AgentController ctrl;
  const ContactPrompt({super.key, required this.ctrl});
  @override
  State<ContactPrompt> createState() => _ContactPromptState();
}

class _ContactPromptState extends State<ContactPrompt> {
  final _name = TextEditingController();
  final _phone = TextEditingController(text: kRuPhonePrefix);
  final _formatter = RuPhoneInputFormatter();
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _name.addListener(() => setState(() {}));
    _phone.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    super.dispose();
  }

  bool get _phoneOk => isCompleteRuPhone(_phone.text);
  bool get _ok => _name.text.trim().isNotEmpty || _phoneOk;

  Future<void> _save() async {
    setState(() => _failed = false);
    final ok = await widget.ctrl.saveContact(
      name: _name.text.trim(),
      phone: _phoneOk ? ruPhoneE164(_phone.text) : null,
    );
    if (!ok && mounted) setState(() => _failed = true);
  }

  InputDecoration _decoration(String hint) => InputDecoration(
        hintText: hint,
        hintStyle: const TextStyle(color: Color(0xFF6B7768)),
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(7)),
        focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(7), borderSide: const BorderSide(color: YpColors.green, width: 1.5)),
      );

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.ctrl;
    return Material(
      color: YpColors.surface,
      borderRadius: BorderRadius.circular(16),
      elevation: 12,
      child: Container(
        width: 420,
        padding: const EdgeInsets.fromLTRB(28, 24, 28, 22),
        child: Obx(() => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Как к вам обращаться?',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: YpColors.text)),
              const SizedBox(height: 8),
              Text(
                ctrl.companyName.value.isEmpty
                    ? 'Компьютер подключён к поддержке. Оставьте имя и телефон — так IT-отдел быстрее вам поможет.'
                    : 'Компьютер подключён к поддержке «${ctrl.companyName.value}». Оставьте имя и телефон — '
                        'так IT-отдел быстрее вам поможет.',
                style: const TextStyle(fontSize: 13, color: YpColors.body, height: 1.45),
              ),
              const SizedBox(height: 14),
              TextField(controller: _name, keyboardType: TextInputType.name, decoration: _decoration('Иванов Иван')),
              const SizedBox(height: 10),
              TextField(
                controller: _phone,
                keyboardType: TextInputType.phone,
                inputFormatters: [_formatter],
                decoration: _decoration(kRuPhoneMask),
              ),
              if (_failed) ...[
                const SizedBox(height: 10),
                const Text('Не удалось сохранить. Проверьте интернет и попробуйте ещё раз.',
                    style: TextStyle(fontSize: 12.5, color: Color(0xFFB91C1C))),
              ],
              const SizedBox(height: 18),
              Row(children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: ctrl.contactSaving.value ? null : ctrl.skipContact,
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 13),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                    child: const Text('Позже', style: TextStyle(fontSize: 14, color: YpColors.body)),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: ElevatedButton(
                    onPressed: !_ok || ctrl.contactSaving.value ? null : _save,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: YpColors.lime,
                      foregroundColor: YpColors.onLime,
                      disabledBackgroundColor: YpColors.greenSoft,
                      elevation: 0,
                      padding: const EdgeInsets.symmetric(vertical: 13),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                    child: ctrl.contactSaving.value
                        ? const SizedBox(
                            width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: YpColors.onLime))
                        : const Text('Сохранить', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                  ),
                ),
              ]),
            ])),
      ),
    );
  }
}
