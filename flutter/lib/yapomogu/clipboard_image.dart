import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';

// [agent] Ctrl+V of a picture in the chat: a screenshot from the clipboard (Win+Shift+S, PrtScn) or a
// copied picture file. Flutter reads only text from the clipboard, so Windows' own clipboard is read by
// PowerShell, like screenshot.dart. Wider than _maxWidth is scaled down (the bridge's 8 MB limit).

const _maxWidth = 2560;
const _script = r'''
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$img = [System.Windows.Forms.Clipboard]::GetImage()
if ($img -eq $null) {
  foreach ($f in [System.Windows.Forms.Clipboard]::GetFileDropList()) {
    if ($f -match '\.(png|jpe?g|bmp|gif)$') { $img = [System.Drawing.Image]::FromFile($f); break }
  }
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

/// The PowerShell that saves the clipboard picture to [out] as PNG (exit 3 — no picture).
String clipboardImageScript(String out) =>
    _script.replaceAll('MAXW', '$_maxWidth').replaceAll('OUT', out.replaceAll("'", "''"));

/// PNG of the picture in the clipboard, or null (no picture, not Windows, PowerShell failed).
Future<Uint8List?> readClipboardImage() async {
  if (!Platform.isWindows) return null;
  final out = File('${Directory.systemTemp.path}\\yp-paste-${DateTime.now().millisecondsSinceEpoch}.png');
  try {
    final r = await Process.run('powershell', ['-NoProfile', '-NonInteractive', '-STA', '-Command',
        clipboardImageScript(out.path)]);
    if (r.exitCode != 0 || !await out.exists()) return null;
    return await out.readAsBytes();
  } catch (_) {
    return null;
  } finally {
    if (await out.exists()) await out.delete();
  }
}

/// Ctrl+V in the chat: text is pasted by the text field as usual (null here); only a clipboard without
/// text is asked for a picture.
Future<Uint8List?> pastedImage({
  Future<String?> Function()? text,
  Future<Uint8List?> Function() image = readClipboardImage,
}) async {
  final t = await (text ?? _clipboardText)();
  if (t != null && t.isNotEmpty) return null;
  return image();
}

Future<String?> _clipboardText() async => (await Clipboard.getData(Clipboard.kTextPlain))?.text;
