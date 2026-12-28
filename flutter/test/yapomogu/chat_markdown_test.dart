import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/yapomogu/chat_markdown.dart';

String show(List<MdRun> runs) => runs.join('|');

void main() {
  test('plain text is one run', () {
    expect(show(mdInline('Не печатает принтер')), 'Не печатает принтер[]');
    expect(show(mdInline('2*3*4 = 24')), '2*3*4 = 24[]');
  });

  test('bold, italic, links', () {
    expect(show(mdInline('Срочно **сегодня**, *после обеда*')),
        'Срочно []|сегодня[bold]|, []|после обеда[italic]');
    expect(show(mdInline('**а** и *б*')), 'а[bold]| и []|б[italic]');
    expect(show(mdInline('смотри [инструкцию](https://x.ru/a?b=1)')),
        'смотри []|инструкцию[link]https://x.ru/a?b=1');
    expect(show(mdInline('сайт https://yapomogu.com тут')),
        'сайт []|https://yapomogu.com[link]https://yapomogu.com| тут[]');
  });

  test('lists get their markers', () {
    final lines = mdLines('Делал:\n- перезагрузил\n2. проверил **кабель**');
    expect(lines.map(show).toList(), ['Делал:[]', '•  []|перезагрузил[]', '2.  []|проверил []|кабель[bold]']);
  });

  test('the buttons wrap the selection or insert at the cursor', () {
    const v = TextEditingValue(text: 'очень срочно', selection: TextSelection(baseOffset: 6, extentOffset: 12));
    final b = mdWrap(v, '**');
    expect(b.text, 'очень **срочно**');
    expect(b.selection.textInside(b.text), 'срочно');
    final empty = mdWrap(const TextEditingValue(text: 'а ', selection: TextSelection.collapsed(offset: 2)), '*');
    expect(empty.text, 'а **');
    expect(empty.selection.baseOffset, 3);
  });

  test('list button marks the selected lines once', () {
    const v = TextEditingValue(text: 'Делал:\nперезагрузил\n- проверил', selection: TextSelection(baseOffset: 8, extentOffset: 28));
    expect(mdList(v).text, 'Делал:\n- перезагрузил\n- проверил');
    expect(mdList(const TextEditingValue(text: '', selection: TextSelection.collapsed(offset: 0))).text, '- ');
  });
}
