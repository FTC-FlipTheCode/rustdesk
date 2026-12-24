import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/yapomogu/clipboard_image.dart';

void main() {
  final png = Uint8List.fromList([137, 80, 78, 71]);

  test('a picture is asked for only when the clipboard has no text', () async {
    var asked = 0;
    Future<Uint8List?> image() async {
      asked++;
      return png;
    }

    expect(await pastedImage(text: () async => 'привет', image: image), isNull);
    expect(asked, 0);
    expect(await pastedImage(text: () async => null, image: image), png);
    expect(await pastedImage(text: () async => '', image: image), png);
    expect(asked, 2);
  });

  test('no picture in the clipboard: nothing to send', () async {
    expect(await pastedImage(text: () async => null, image: () async => null), isNull);
  });

  test('the script reads a screenshot or a copied picture file and writes PNG to the given path', () {
    final s = clipboardImageScript(r"C:\Temp\it's.png");
    expect(s, contains('Clipboard]::GetImage()'));
    expect(s, contains('GetFileDropList()'));
    expect(s, contains(r"Save('C:\Temp\it''s.png'"));
    expect(s, contains('-gt 2560'));
    expect(s, isNot(contains('OUT')));
    expect(s, isNot(contains('MAXW')));
  });
}
