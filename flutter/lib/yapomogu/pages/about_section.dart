import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher_string.dart';

import '../agent_controller.dart' show kYpHotlinePhone;
import '../build_info.dart';
import '../theme.dart';

/// Source of the agent: RustDesk is AGPL-3.0, so the copyright, the licence and a link to the
/// corresponding source must stay visible to everyone who gets the program.
const kYpSourceUrl = 'https://github.com/FTC-FlipTheCode/rustdesk';

/// Rows of Settings -> "About" for the agent (replaces the RustDesk links and blue banner).
class YpAboutSection extends StatelessWidget {
  final String version;
  final String buildDate;
  final String fingerprint;
  final String myId;
  final String license;
  final bool showFingerprint;
  const YpAboutSection({
    super.key,
    required this.version,
    required this.buildDate,
    required this.fingerprint,
    required this.myId,
    required this.license,
    this.showFingerprint = true,
  });

  @override
  Widget build(BuildContext context) {
    Widget row(String label, String value) => SelectionArea(
          child: Text('$label: $value'),
        ).paddingV(4);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SizedBox(height: 8),
      row('Сборка агента', kYpBuild == 0 ? 'разработка' : '$kYpBuild'),
      row('Версия', version),
      row('Дата сборки', buildDate),
      if (showFingerprint) row('Отпечаток', fingerprint),
      row('ID для подключения', myId),
      row('Горячая линия', kYpHotlinePhone),
      const SizedBox(height: 8),
      Container(
        width: double.infinity,
        decoration: BoxDecoration(color: YpColors.greenTint, borderRadius: BorderRadius.circular(8), border: Border.all(color: YpColors.border)),
        padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
        child: SelectionArea(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Я ПОМОГУ! — удалённая поддержка', style: TextStyle(fontWeight: FontWeight.w800, color: YpColors.green)),
            const SizedBox(height: 6),
            Text(
              'Основано на RustDesk © ${DateTime.now().year} Purslane Tech Pte. Ltd.\n$license',
              style: const TextStyle(fontSize: 12, color: YpColors.muted),
            ),
            const SizedBox(height: 4),
            InkWell(
              onTap: () => launchUrlString(kYpSourceUrl),
              child: const Text('Исходный код',
                  style: TextStyle(fontSize: 12, color: YpColors.green, decoration: TextDecoration.underline)),
            ),
          ]),
        ),
      ).paddingV(4),
    ]);
  }
}

extension on Widget {
  Widget paddingV(double v) => Padding(padding: EdgeInsets.symmetric(vertical: v), child: this);
}
