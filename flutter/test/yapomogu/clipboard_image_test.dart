import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/yapomogu/clipboard_image.dart';

void main() {
  final png = Uint8List.fromList([137, 80, 78, 71]);

  test('the clipboard is read only when it has no text', () async {
    var asked = 0;
    Future<ClipboardPaste> read() async {
      asked++;
      return ClipboardPaste(image: png);
    }

    expect(await pasted(text: () async => 'привет', read: read), isNull);
    expect(asked, 0);
    expect((await pasted(text: () async => null, read: read))!.image, png);
    expect((await pasted(text: () async => '', read: read))!.image, png);
    expect(asked, 2);
  });

  test('nothing in the clipboard', () async {
    final p = await pasted(text: () async => null, read: () async => const ClipboardPaste());
    expect(p!.isEmpty, isTrue);
  });

  test('copied files come one path a line (exit 4), anything else is no files', () {
    expect(clipboardFiles(4, 'C:\\Акт.pdf\r\nC:\\setup.exe\r\n\r\n'), ['C:\\Акт.pdf', 'C:\\setup.exe']);
    expect(clipboardFiles(0, 'C:\\x.pdf'), isEmpty);
    expect(clipboardFiles(3, ''), isEmpty);
  });

  test('the script reads files, a bitmap or PNG data and writes PNG to the given path', () {
    final s = clipboardImageScript(r"C:\Temp\it's.png");
    expect(s, contains('GetFileDropList()'));
    expect(s, contains('exit 4'));
    expect(s, contains('Clipboard]::GetImage()'));
    expect(s, contains("ContainsData('PNG')"));
    expect(s, contains(r"Save('C:\Temp\it''s.png'"));
    expect(s, contains('-gt 2560'));
    expect(s, isNot(contains('OUT')));
    expect(s, isNot(contains('MAXW')));
  });
}
