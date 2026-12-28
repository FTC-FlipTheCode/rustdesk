import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';

// [agent] Ctrl+V in the chat: a screenshot from the clipboard (Win+Shift+S, PrtScn, «Копировать» in a
// browser) or files copied in Explorer (any type, sent as attachments). Flutter reads only text from the
// clipboard, so Windows' own clipboard is read by PowerShell, like screenshot.dart. A picture wider than
// _maxWidth is scaled down.

const _maxWidth = 2560;
const _script = r'''
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$files = [System.Windows.Forms.Clipboard]::GetFileDropList()
if ($files.Count -gt 0) {
  [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
  foreach ($f in $files) { [Console]::Out.WriteLine($f) }
  exit 4
}
$img = [System.Windows.Forms.Clipboard]::GetImage()
if ($img -eq $null -and [System.Windows.Forms.Clipboard]::ContainsData('PNG')) {
  $img = [System.Drawing.Image]::FromStream([System.Windows.Forms.Clipboard]::GetData('PNG'))
}
if ($img -eq $null) { exit 3 }
$bmp = New-Object System.Drawing.Bitmap $img
if ($bmp.Width -gt MAXW) {
  $h = [int]($bmp.Height * MAXW / $bmp.Width)
  $small = New-Object System.Drawing.Bitmap MAXW, $h
  $g = [System.Drawing.Graphics]::FromImage($small)
  $g.InterpolationMode = 'HighQualityBicubic'
  $g.DrawImage($bmp, 0, 0, MAXW, $h)
  $bmp = $small
}
$bmp.Save('OUT', [System.Drawing.Imaging.ImageFormat]::Png)
''';

/// The PowerShell that saves the clipboard picture to [out] as PNG (exit 0), lists copied files (exit 4,
/// one path a line) or finds neither (exit 3).
String clipboardImageScript(String out) =>
    _script.replaceAll('MAXW', '$_maxWidth').replaceAll('OUT', out.replaceAll("'", "''"));

/// What Ctrl+V found: a picture, copied files, or nothing ([error] — why, for the client's note).
class ClipboardPaste {
  final Uint8List? image;
  final List<String> files;
  final String? error;
  const ClipboardPaste({this.image, this.files = const [], this.error});
  bool get isEmpty => image == null && files.isEmpty;
}

/// [exitCode]/[stdout] of the script → files (exit 4); a picture is read from the output file by the caller.
List<String> clipboardFiles(int exitCode, String stdout) => exitCode == 4
    ? const LineSplitter().convert(stdout).map((l) => l.trim()).where((l) => l.isNotEmpty).toList()
    : const [];

Future<ClipboardPaste> readClipboard() async {
  if (!Platform.isWindows) return const ClipboardPaste(error: 'not_windows');
  final out = File('${Directory.systemTemp.path}\\yp-paste-${DateTime.now().millisecondsSinceEpoch}.png');
  try {
    final r = await Process.run('powershell', ['-NoProfile', '-NonInteractive', '-STA', '-Command',
        clipboardImageScript(out.path)], stdoutEncoding: utf8);
    final files = clipboardFiles(r.exitCode, '${r.stdout}');
    if (files.isNotEmpty) return ClipboardPaste(files: files);
    if (r.exitCode == 0 && await out.exists()) return ClipboardPaste(image: await out.readAsBytes());
    if (r.exitCode == 3) return const ClipboardPaste();
    return ClipboardPaste(error: 'powershell exit ${r.exitCode}: ${'${r.stderr}'.trim()}');
  } catch (e) {
    return ClipboardPaste(error: '$e');
  } finally {
    if (await out.exists()) await out.delete();
  }
}

/// Ctrl+V in the chat: text is pasted by the text field as usual (null here); only a clipboard without
/// text is asked for a picture or files.
Future<ClipboardPaste?> pasted({
  Future<String?> Function()? text,
  Future<ClipboardPaste> Function() read = readClipboard,
}) async {
  final t = await (text ?? _clipboardText)();
  if (t != null && t.isNotEmpty) return null;
  return read();
}

Future<String?> _clipboardText() async {
  try {
    return (await Clipboard.getData(Clipboard.kTextPlain))?.text;
  } catch (_) {
    return null; // a picture-only clipboard may throw on some Windows builds: treat as «no text»
  }
}
