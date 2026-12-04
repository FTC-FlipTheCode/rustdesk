import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/yapomogu/pages/about_section.dart';

void main() {
  testWidgets('About shows the agent build, hotline and keeps the AGPL notice with the source link', (t) async {
    await t.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: YpAboutSection(
          version: '1.5.3', buildDate: '2026-12-05', fingerprint: 'ab:cd', myId: '111257192',
          license: 'GNU Affero General Public License v3.0',
        ),
      ),
    ));
    expect(find.textContaining('Сборка агента'), findsOneWidget);
    expect(find.textContaining('8 800 775-75-75'), findsOneWidget);
    expect(find.textContaining('111257192'), findsOneWidget);
    expect(find.textContaining('Основано на RustDesk'), findsOneWidget);
    expect(find.textContaining('Affero'), findsOneWidget);
    expect(find.text('Исходный код'), findsOneWidget);
    expect(find.textContaining('rustdesk.com'), findsNothing);
    expect(kYpSourceUrl, startsWith('https://github.com/'));
  });
}
