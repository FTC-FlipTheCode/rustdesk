import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:url_launcher/url_launcher_string.dart';

import '../agent_controller.dart';
import '../bridge_client.dart';
import '../theme.dart';

// [agent] Task 33: consent to personal data processing — the tick on the registration screens and the
// modal dialog for a registered PC when the bridge has a new version of the text.

/// Opens [url] in the default browser; only http(s).
Future<void> openInBrowser(String url) async {
  final u = Uri.tryParse(url);
  if (u == null || (u.scheme != 'https' && u.scheme != 'http')) return;
  try {
    await launchUrlString(url, mode: LaunchMode.externalApplication);
  } catch (_) {}
}

/// «Я согласен(на) на обработку персональных данных»; the words after «согласен(на)» open the text.
class ConsentCheckbox extends StatelessWidget {
  final bool value;
  final String url;
  final ValueChanged<bool>? onChanged;
  const ConsentCheckbox({super.key, required this.value, required this.url, this.onChanged});

  @override
  Widget build(BuildContext context) {
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SizedBox(
        width: 28,
        height: 28,
        child: Checkbox(
          value: value,
          onChanged: onChanged == null ? null : (v) => onChanged!(v == true),
          activeColor: YpColors.green,
          side: const BorderSide(color: YpColors.muted, width: 1.5),
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
      ),
      const SizedBox(width: 6),
      Expanded(
        child: Padding(
          padding: const EdgeInsets.only(top: 5),
          child: Wrap(children: [
            GestureDetector(
              onTap: onChanged == null ? null : () => onChanged!(!value),
              child: const Text('Я согласен(на) ', style: TextStyle(fontSize: 13, color: YpColors.text)),
            ),
            MouseRegion(
              cursor: url.isEmpty ? MouseCursor.defer : SystemMouseCursors.click,
              child: GestureDetector(
                onTap: url.isEmpty ? null : () => openInBrowser(url),
                child: Text('на обработку персональных данных',
                    style: TextStyle(
                        fontSize: 13,
                        color: url.isEmpty ? YpColors.text : YpColors.green,
                        decoration: url.isEmpty ? null : TextDecoration.underline,
                        decorationColor: YpColors.green)),
              ),
            ),
          ]),
        ),
      ),
    ]);
  }
}

/// Covers the whole agent window while a registered PC has to accept a (new) consent text.
/// It cannot be dismissed: the only way out is to accept.
class ConsentGate extends StatelessWidget {
  final AgentController ctrl;
  const ConsentGate({super.key, required this.ctrl});

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final c = ctrl.consentToAccept.value;
      if (c == null) return const SizedBox.shrink();
      return Stack(children: [
        const ModalBarrier(dismissible: false, color: Color(0x8A1B2B1F)),
        Center(child: _ConsentDialog(key: ValueKey(c.version), ctrl: ctrl, consent: c)),
      ]);
    });
  }
}

class _ConsentDialog extends StatefulWidget {
  final AgentController ctrl;
  final ConsentInfo consent;
  const _ConsentDialog({super.key, required this.ctrl, required this.consent});
  @override
  State<_ConsentDialog> createState() => _ConsentDialogState();
}

class _ConsentDialogState extends State<_ConsentDialog> {
  bool _checked = false;

  @override
  Widget build(BuildContext context) {
    final c = widget.consent;
    final ctrl = widget.ctrl;
    return Material(
      color: YpColors.surface,
      borderRadius: BorderRadius.circular(16),
      elevation: 12,
      child: Container(
        width: 440,
        padding: const EdgeInsets.fromLTRB(28, 24, 28, 22),
        child: Obx(() => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Согласие на обработку персональных данных',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: YpColors.text)),
              const SizedBox(height: 10),
              Text(
                c.acceptedVersion == null
                    ? 'Чтобы IT-отдел мог помогать вам через этот компьютер, нам нужно ваше согласие '
                        'на обработку персональных данных.'
                    : 'Текст согласия на обработку персональных данных обновился. '
                        'Прочитайте новую редакцию и подтвердите согласие.',
                style: const TextStyle(fontSize: 13, color: YpColors.body, height: 1.45),
              ),
              if (c.url.isNotEmpty) ...[
                const SizedBox(height: 10),
                TextButton.icon(
                  onPressed: () => openInBrowser(c.url),
                  icon: const Icon(Icons.open_in_new, size: 16),
                  label: const Text('Открыть текст согласия'),
                  style: TextButton.styleFrom(foregroundColor: YpColors.green, padding: EdgeInsets.zero),
                ),
              ],
              const SizedBox(height: 10),
              ConsentCheckbox(
                value: _checked,
                url: c.url,
                onChanged: ctrl.consentSaving.value ? null : (v) => setState(() => _checked = v),
              ),
              if (ctrl.consentError.value.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(ctrl.consentError.value, style: const TextStyle(fontSize: 12.5, color: Color(0xFFB91C1C))),
              ],
              const SizedBox(height: 18),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: !_checked || ctrl.consentSaving.value ? null : ctrl.acceptConsent,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: YpColors.lime,
                    foregroundColor: YpColors.onLime,
                    disabledBackgroundColor: YpColors.greenSoft,
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(vertical: 13),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  child: ctrl.consentSaving.value
                      ? const SizedBox(
                          width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: YpColors.onLime))
                      : const Text('Принимаю', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                ),
              ),
            ])),
      ),
    );
  }
}
