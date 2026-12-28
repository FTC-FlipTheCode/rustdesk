import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher_string.dart';

// [agent] Light formatting in the chat, the markdown Chatwoot itself uses: **жирный**, *курсив*,
// «- » / «1. » lists, [текст](https://…) and bare links. The bridge turns the same marks into HTML for GLPI.

enum MdStyle { plain, bold, italic, link }

class MdRun {
  final String text;
  final Set<MdStyle> styles;
  final String? url;
  const MdRun(this.text, [this.styles = const {}, this.url]);
  @override
  String toString() => '$text${styles.map((s) => s.name).toList()}${url ?? ''}';
}

final _link = RegExp(r'\[([^\]\n]+)\]\((https?://[^\s)]+)\)');
final _url = RegExp(r'https?://[^\s<>()]+');
final _bold = RegExp(r'\*\*(?=\S)(.+?)(?<=\S)\*\*');
final _italic = RegExp(r'(?<![\*\w])\*(?=\S)([^*\n]+?)(?<=\S)\*(?![\*\w])');
final _bullet = RegExp(r'^\s*[-•]\s+(.*)$');
final _numbered = RegExp(r'^\s*(\d+)[.)]\s+(.*)$');

/// One line's runs: links, then bold, then italic inside the rest.
List<MdRun> mdInline(String line) {
  final out = <MdRun>[];
  var pos = 0;
  for (final m in _link.allMatches(line)) {
    out.addAll(_marks(line.substring(pos, m.start)));
    out.add(MdRun(m.group(1)!, {MdStyle.link}, m.group(2)));
    pos = m.end;
  }
  out.addAll(_marks(line.substring(pos)));
  return out;
}

List<MdRun> _marks(String text) {
  final out = <MdRun>[];
  var pos = 0;
  for (final m in _bold.allMatches(text)) {
    out.addAll(_italics(text.substring(pos, m.start), const {}));
    out.addAll(_italics(m.group(1)!, const {MdStyle.bold}));
    pos = m.end;
  }
  out.addAll(_italics(text.substring(pos), const {}));
  return out;
}

List<MdRun> _italics(String text, Set<MdStyle> base) {
  final out = <MdRun>[];
  var pos = 0;
  for (final m in _italic.allMatches(text)) {
    out.addAll(_urls(text.substring(pos, m.start), base));
    out.addAll(_urls(m.group(1)!, {...base, MdStyle.italic}));
    pos = m.end;
  }
  out.addAll(_urls(text.substring(pos), base));
  return out;
}

List<MdRun> _urls(String text, Set<MdStyle> base) {
  final out = <MdRun>[];
  var pos = 0;
  for (final m in _url.allMatches(text)) {
    if (m.start > pos) out.add(MdRun(text.substring(pos, m.start), base));
    out.add(MdRun(m.group(0)!, {...base, MdStyle.link}, m.group(0)));
    pos = m.end;
  }
  if (pos < text.length) out.add(MdRun(text.substring(pos), base));
  return out;
}

/// The message as lines of runs; a list item starts with its marker («• », «2. »).
List<List<MdRun>> mdLines(String text) => text.split('\n').map((line) {
      final b = _bullet.firstMatch(line);
      if (b != null) return [const MdRun('•  '), ...mdInline(b.group(1)!)];
      final n = _numbered.firstMatch(line);
      if (n != null) return [MdRun('${n.group(1)}.  '), ...mdInline(n.group(2)!)];
      return mdInline(line);
    }).toList();

/// Selectable formatted text for a chat bubble; links open in the browser.
class ChatText extends StatelessWidget {
  final String text;
  final TextStyle style;
  final Color linkColor;
  const ChatText(this.text, {super.key, required this.style, required this.linkColor});

  @override
  Widget build(BuildContext context) {
    final spans = <InlineSpan>[];
    final lines = mdLines(text);
    for (var i = 0; i < lines.length; i++) {
      for (final r in lines[i]) {
        final s = r.styles;
        spans.add(TextSpan(
          text: r.text,
          style: TextStyle(
            fontWeight: s.contains(MdStyle.bold) ? FontWeight.w700 : null,
            fontStyle: s.contains(MdStyle.italic) ? FontStyle.italic : null,
            color: s.contains(MdStyle.link) ? linkColor : null,
            decoration: s.contains(MdStyle.link) ? TextDecoration.underline : null,
          ),
          recognizer: r.url == null ? null : (TapGestureRecognizer()..onTap = () => launchUrlString(r.url!)),
        ));
      }
      if (i < lines.length - 1) spans.add(const TextSpan(text: '\n'));
    }
    return SelectableText.rich(TextSpan(style: style, children: spans));
  }
}

/// The formatting buttons' edits on the input: wrap the selection (or insert the marks at the cursor).
TextEditingValue mdWrap(TextEditingValue v, String mark) {
  final sel = v.selection.isValid ? v.selection : TextSelection.collapsed(offset: v.text.length);
  final picked = sel.textInside(v.text);
  final text = sel.textBefore(v.text) + mark + picked + mark + sel.textAfter(v.text);
  final start = sel.start + mark.length;
  return TextEditingValue(
      text: text, selection: TextSelection(baseOffset: start, extentOffset: start + picked.length));
}

/// «- » in front of every selected line (or the cursor's line).
TextEditingValue mdList(TextEditingValue v) {
  final sel = v.selection.isValid ? v.selection : TextSelection.collapsed(offset: v.text.length);
  final from = sel.start == 0 ? 0 : v.text.lastIndexOf('\n', sel.start - 1) + 1;
  var to = v.text.indexOf('\n', sel.end);
  if (to < 0) to = v.text.length;
  final block = v.text.substring(from, to).split('\n').map((l) => _bullet.hasMatch(l) ? l : '- $l').join('\n');
  final text = v.text.substring(0, from) + block + v.text.substring(to);
  return TextEditingValue(text: text, selection: TextSelection.collapsed(offset: from + block.length));
}
