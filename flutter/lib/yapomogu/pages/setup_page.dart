import 'package:flutter/material.dart';
import 'package:get/get.dart';
import '../agent_controller.dart';
import '../phone_format.dart';
import '../theme.dart';
import 'consent.dart';

class SetupPage extends StatefulWidget {
  const SetupPage({super.key});
  @override
  State<SetupPage> createState() => _SetupPageState();
}

class _SetupPageState extends State<SetupPage> {
  final _innCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController(text: kRuPhonePrefix);
  final _nameCtrl = TextEditingController();
  final _branchCtrl = TextEditingController();
  final _phoneFormatter = RuPhoneInputFormatter();
  bool _usePhone = true;
  /// Task 42: the branch picked from the company's list; [_otherBranch] — «Другой филиал», typed in.
  int? _branchId;
  bool _otherBranch = false;

  @override
  void initState() {
    super.initState();
    // Buttons wait for a complete phone / a name: rebuild as the client types.
    _phoneCtrl.addListener(_changed);
    _nameCtrl.addListener(_changed);
    _branchCtrl.addListener(_changed);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _innCtrl.dispose();
    _phoneCtrl.dispose();
    _nameCtrl.dispose();
    _branchCtrl.dispose();
    super.dispose();
  }

  bool get _phoneOk => isCompleteRuPhone(_phoneCtrl.text);
  bool get _nameOk => _nameCtrl.text.trim().isNotEmpty;

  /// A branch is named: picked from the list, or typed in (no list, or «Другой филиал»).
  bool _branchOk(AgentController ctrl) {
    final typed = ctrl.branches.isEmpty || _otherBranch;
    return typed ? _branchCtrl.text.trim().isNotEmpty : ctrl.branches.any((b) => b.id == _branchId);
  }

  int? _branchIdToSend(AgentController ctrl) =>
      !_otherBranch && ctrl.branches.any((b) => b.id == _branchId) ? _branchId : null;

  String? _branchTextToSend(AgentController ctrl) =>
      ctrl.branches.isEmpty || _otherBranch ? _branchCtrl.text.trim() : null;

  static const _otherValue = -1;

  /// Task 42: where this PC stands — the company's branch, or typed in when it is not in the list.
  List<Widget> _branchPicker(AgentController ctrl) {
    final list = ctrl.branches;
    return [
      _label('Филиал / офис'),
      if (list.isNotEmpty)
        DropdownButtonFormField<int>(
          value: _otherBranch ? _otherValue : (list.any((b) => b.id == _branchId) ? _branchId : null),
          isExpanded: true,
          hint: const Text('Выберите филиал', style: TextStyle(color: Color(0xFF6B7768))),
          decoration: _decoration(''),
          items: [
            for (final b in list) DropdownMenuItem(value: b.id, child: Text(b.name, overflow: TextOverflow.ellipsis)),
            const DropdownMenuItem(value: _otherValue, child: Text('Другой — ввести адрес')),
          ],
          onChanged: ctrl.isLoading.value
              ? null
              : (v) => setState(() {
                    _otherBranch = v == _otherValue;
                    _branchId = v == _otherValue ? null : v;
                  }),
        ),
      if (list.isEmpty || _otherBranch) ...[
        if (list.isNotEmpty) const SizedBox(height: 8),
        _textField(_branchCtrl, 'Например: ул. Ленина, 12', TextInputType.streetAddress),
      ],
      const SizedBox(height: 14),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = Get.find<AgentController>();
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
              colors: [Color(0xFFFBFFF3), Color(0xFFE9F7C8)]),
        ),
        child: Center(child: SingleChildScrollView(child: Obx(() => _buildCard(ctrl)))),
      ),
    );
  }

  Widget _buildCard(AgentController ctrl) {
    final step = ctrl.step.value;
    return Container(
      width: 400,
      padding: const EdgeInsets.fromLTRB(34, 30, 34, 30),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [BoxShadow(color: const Color(0xFF107031).withOpacity(.14), blurRadius: 64, offset: const Offset(0, 24))],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Center(child: YpLogo(width: 180)),
          const SizedBox(height: 18),
          _StepDots(currentIndex: _stepIndex(step)),
          const SizedBox(height: 22),
          if (step == SetupStep.inn) ..._innStep(ctrl),
          if (step == SetupStep.contact) ..._contactStep(ctrl),
          if (step == SetupStep.needsClarification) ..._clarificationStep(ctrl),
          if (step == SetupStep.waiting) ..._waitingStep(ctrl),
          if (step == SetupStep.newCompany) ..._newCompanyStep(ctrl),
          if (step == SetupStep.newCompanyPending) ..._newCompanyPendingStep(),
        ],
      ),
    );
  }

  int _stepIndex(SetupStep s) {
    if (s == SetupStep.inn) return 0;
    if (s == SetupStep.contact || s == SetupStep.needsClarification || s == SetupStep.newCompany) return 1;
    return 2;
  }

  List<Widget> _innStep(AgentController ctrl) => [
    const Text('Ваша организация', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
    const SizedBox(height: 6),
    const Text('Введите ИНН компании — мы найдём её в системе', style: TextStyle(fontSize: 13, color: Color(0xFF5C685A))),
    const SizedBox(height: 18),
    _label('ИНН организации'),
    _textField(_innCtrl, '7701234567', TextInputType.number),
    if (ctrl.error.value.isNotEmpty) ...[
      const SizedBox(height: 8),
      // Selectable so the client can copy the hotline number.
      SelectableText(ctrl.error.value, style: const TextStyle(fontSize: 12, color: Color(0xFFDC2626))),
    ],
    ..._consent(ctrl, always: true),
    const SizedBox(height: 16),
    _primaryBtn('Далее', ctrl.isLoading.value, () => ctrl.submitInn(_innCtrl.text), enabled: ctrl.consentOk),
  ];

  /// The consent tick (task 33): always on the INN and request screens, on the others only when the
  /// bridge asked for it again. Hidden while the bridge has not said what text to show.
  List<Widget> _consent(AgentController ctrl, {bool always = false}) {
    final c = ctrl.consent.value;
    if (c == null || !c.known || !(always || ctrl.consentAskAgain.value)) return const [];
    return [
      const SizedBox(height: 14),
      ConsentCheckbox(
        value: ctrl.consentCheckedVersion.value == c.version && c.version != 0,
        url: c.url,
        onChanged: ctrl.isLoading.value ? null : ctrl.setConsentChecked,
      ),
    ];
  }

  Widget _phoneField() => TextField(
    controller: _phoneCtrl,
    keyboardType: TextInputType.phone,
    inputFormatters: [_phoneFormatter],
    decoration: _decoration(kRuPhoneMask),
  );

  List<Widget> _contactStep(AgentController ctrl) => [
    Text(ctrl.companyName.value, style: const TextStyle(fontSize: 13, color: Color(0xFF107031), fontWeight: FontWeight.w600)),
    const SizedBox(height: 8),
    const Text('Где стоит компьютер и кто вы?', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
    const SizedBox(height: 6),
    const Text('Выберите филиал и укажите телефон или ФИО', style: TextStyle(fontSize: 13, color: Color(0xFF5C685A))),
    const SizedBox(height: 16),
    ..._branchPicker(ctrl),
    Row(children: [
      _toggleBtn('Телефон', _usePhone, () => setState(() => _usePhone = true)),
      const SizedBox(width: 8),
      _toggleBtn('ФИО', !_usePhone, () => setState(() => _usePhone = false)),
    ]),
    const SizedBox(height: 12),
    if (_usePhone) ...[
      _label('Номер телефона'),
      _phoneField(),
    ] else ...[
      _label('Фамилия Имя'),
      _textField(_nameCtrl, 'Иванов Иван', TextInputType.name),
    ],
    if (ctrl.error.value.isNotEmpty) ...[
      const SizedBox(height: 8),
      Text(ctrl.error.value, style: const TextStyle(fontSize: 12, color: Color(0xFFDC2626))),
    ],
    ..._consent(ctrl),
    const SizedBox(height: 16),
    _primaryBtn('Подключить компьютер', ctrl.isLoading.value, () => ctrl.submitContact(
      phone: _usePhone ? ruPhoneE164(_phoneCtrl.text) : null,
      name: !_usePhone ? _nameCtrl.text : null,
      branchId: _branchIdToSend(ctrl),
      branchText: _branchTextToSend(ctrl),
    ), enabled: (_usePhone ? _phoneOk : _nameOk) && _branchOk(ctrl) && ctrl.consentOk),
  ];

  List<Widget> _clarificationStep(AgentController ctrl) {
    final needPhone = ctrl.clarificationHint.value == 'add_phone';
    return [
      const Text('Уточните данные', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
      const SizedBox(height: 6),
      Text(
        needPhone ? 'Найдено несколько человек с таким именем. Добавьте номер телефона.' : 'Найдено несколько человек с таким номером. Добавьте ФИО.',
        style: const TextStyle(fontSize: 13, color: Color(0xFF5C685A)),
      ),
      const SizedBox(height: 16),
      if (needPhone) ...[
        _label('Номер телефона'),
        _phoneField(),
      ] else ...[
        _label('Фамилия Имя'),
        _textField(_nameCtrl, 'Иванов Иван', TextInputType.name),
      ],
      if (ctrl.error.value.isNotEmpty) ...[
        const SizedBox(height: 8),
        Text(ctrl.error.value, style: const TextStyle(fontSize: 12, color: Color(0xFFDC2626))),
      ],
      ..._consent(ctrl),
      const SizedBox(height: 16),
      _primaryBtn('Отправить', ctrl.isLoading.value, () => ctrl.submitContact(
        phone: needPhone ? ruPhoneE164(_phoneCtrl.text) : null,
        name: !needPhone ? _nameCtrl.text : null,
        branchId: _branchIdToSend(ctrl),
        branchText: _branchTextToSend(ctrl),
      ), enabled: (needPhone ? _phoneOk : _nameOk) && ctrl.consentOk),
    ];
  }

  /// Task 34: the INN is not in GLPI — a connection request instead of a dead end.
  List<Widget> _newCompanyStep(AgentController ctrl) => [
    const Text('Организация не найдена', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
    const SizedBox(height: 6),
    Text('Организация с ИНН ${ctrl.newCompanyInn.value} не найдена. Оставьте заявку на подключение — '
        'мы свяжемся с вами.', style: const TextStyle(fontSize: 13, color: YpColors.body, height: 1.45)),
    const SizedBox(height: 16),
    _label('Как к вам обращаться'),
    _textField(_nameCtrl, 'Иванов Иван', TextInputType.name),
    const SizedBox(height: 12),
    _label('Номер телефона'),
    _phoneField(),
    if (ctrl.error.value.isNotEmpty) ...[
      const SizedBox(height: 8),
      SelectableText(ctrl.error.value, style: const TextStyle(fontSize: 12, color: Color(0xFFDC2626))),
    ],
    ..._consent(ctrl, always: true),
    const SizedBox(height: 16),
    _primaryBtn('Отправить заявку', ctrl.isLoading.value,
        () => ctrl.submitNewCompany(name: _nameCtrl.text, phone: ruPhoneE164(_phoneCtrl.text)),
        enabled: _nameOk && _phoneOk && ctrl.consentOk),
    const SizedBox(height: 8),
    _ghostBtn('Изменить ИНН', ctrl.isLoading.value ? null : ctrl.backToInn),
  ];

  /// The connection request is with the technicians: no chat and no tickets until they link the PC.
  List<Widget> _newCompanyPendingStep() => [
    const Center(child: Icon(Icons.mark_email_read_outlined, size: 52, color: YpColors.green)),
    const SizedBox(height: 16),
    const Center(child: Text('Заявка на подключение отправлена', textAlign: TextAlign.center,
        style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
    const SizedBox(height: 8),
    const Center(child: Text('Мы проверим данные и подключим компьютер.', textAlign: TextAlign.center,
        style: TextStyle(fontSize: 13, color: YpColors.body))),
    const SizedBox(height: 18),
    const Center(child: Text('Срочный вопрос — звоните на горячую линию', textAlign: TextAlign.center,
        style: TextStyle(fontSize: 12, color: YpColors.muted))),
    const SizedBox(height: 4),
    const Center(child: SelectableText(kYpHotlinePhone,
        style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: YpColors.text))),
  ];

  List<Widget> _waitingStep(AgentController ctrl) => [
    const Center(child: SizedBox(width: 52, height: 52, child: CircularProgressIndicator(strokeWidth: 4, color: Color(0xFF107031)))),
    const SizedBox(height: 20),
    const Center(child: Text('Ожидаем подтверждения', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
    const SizedBox(height: 8),
    const Center(child: Text('Техник проверит ваши данные и активирует устройство.', textAlign: TextAlign.center, style: TextStyle(fontSize: 13, color: Color(0xFF5C685A)))),
    const SizedBox(height: 20),
    _ghostBtn('Написать в IT прямо сейчас', () {
      // Open chat even before confirmed — sends via Chatwoot pending flow
      ctrl.step.value = SetupStep.confirmed; // temporary to show chat
    }),
  ];

  Widget _label(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 5),
    child: Text(text.toUpperCase(), style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: Color(0xFF44503F), letterSpacing: .4)),
  );

  Widget _textField(TextEditingController c, String hint, TextInputType type) => TextField(
    controller: c,
    keyboardType: type,
    decoration: _decoration(hint),
  );

  InputDecoration _decoration(String hint) => InputDecoration(
      hintText: hint,
      hintStyle: const TextStyle(color: Color(0xFF6B7768)),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(7), borderSide: const BorderSide(color: Color(0xFFCCD8B8))),
      focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(7), borderSide: const BorderSide(color: Color(0xFF107031), width: 1.5)),
  );

  Widget _primaryBtn(String label, bool loading, VoidCallback onTap, {bool enabled = true}) => SizedBox(
    width: double.infinity,
    child: ElevatedButton(
      onPressed: loading || !enabled ? null : onTap,
      style: ElevatedButton.styleFrom(
        backgroundColor: YpColors.lime,
        disabledBackgroundColor: YpColors.greenSoft,
        elevation: 0,
        padding: const EdgeInsets.symmetric(vertical: 14),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      child: loading
          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: YpColors.onLime))
          : Text(label, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700,
              color: enabled ? YpColors.onLime : YpColors.muted)),
    ),
  );

  Widget _ghostBtn(String label, VoidCallback? onTap) => SizedBox(
    width: double.infinity,
    child: OutlinedButton(
      onPressed: onTap,
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(vertical: 11),
        side: const BorderSide(color: Color(0xFFCCD8B8)),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
      ),
      child: Text(label, style: const TextStyle(fontSize: 14, color: Color(0xFF5C685A))),
    ),
  );

  Widget _toggleBtn(String label, bool selected, VoidCallback onTap) => Expanded(
    child: GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 9),
        decoration: BoxDecoration(
          border: Border.all(color: selected ? const Color(0xFF107031) : const Color(0xFFCCD8B8)),
          borderRadius: BorderRadius.circular(7),
          color: selected ? const Color(0xFFF3FBE3) : Colors.white,
        ),
        child: Center(child: Text(label, style: TextStyle(fontSize: 13, fontWeight: selected ? FontWeight.w600 : FontWeight.normal, color: selected ? const Color(0xFF0E5F2A) : const Color(0xFF44503F)))),
      ),
    ),
  );
}

class _StepDots extends StatelessWidget {
  final int currentIndex;
  const _StepDots({required this.currentIndex});

  @override
  Widget build(BuildContext context) {
    return Row(children: [
      for (int i = 0; i < 3; i++) ...[
        _dot(i),
        if (i < 2) _line(i),
      ],
    ]);
  }

  Widget _dot(int i) {
    final isDone = i < currentIndex;
    final isActive = i == currentIndex;
    return Container(
      width: 26, height: 26,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: isDone ? const Color(0xFF2E9E4F) : isActive ? const Color(0xFF107031) : const Color(0xFFDEE8CB),
      ),
      child: Center(child: isDone
          ? const Icon(Icons.check, size: 14, color: Colors.white)
          : Text('${i + 1}', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: isActive ? Colors.white : const Color(0xFF5C685A)))),
    );
  }

  Widget _line(int i) => Expanded(
    child: Container(height: 2, color: i < currentIndex ? const Color(0xFF2E9E4F) : const Color(0xFFDEE8CB)),
  );
}
