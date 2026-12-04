import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

/// flutter/.gitignore (upstream) ignores `*svg`: a logo can work locally and be missing from the
/// commit, as `assets/yapomogu_logo.svg` was in agent-v3. Every asset the agent names must be in git.
void main() {
  test('every asset referenced by the agent UI is in the repository', () {
    final refs = <String>{};
    final pattern = RegExp(r"'(assets/[^'$]+)'");
    for (final f in Directory('lib/yapomogu').listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart')) continue;
      refs.addAll(pattern.allMatches(f.readAsStringSync()).map((m) => m.group(1)!));
    }
    expect(refs, isNotEmpty);
    final missing = refs.where((r) => !File(r).existsSync()).toList();
    expect(missing, isEmpty, reason: 'missing assets: $missing');
    // Only files directly under assets/ are bundled (pubspec lists `- assets/`, not subfolders).
    expect(refs.where((r) => r.substring('assets/'.length).contains('/')), isEmpty);
  });

  test('the brand font files listed in pubspec exist', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final fonts = RegExp(r'asset: (assets/OpenSans-[A-Za-z]+\.ttf)').allMatches(pubspec).map((m) => m.group(1)!).toList();
    expect(fonts, hasLength(4));
    for (final f in fonts) {
      expect(File(f).existsSync(), isTrue, reason: f);
    }
  });

  // The tab-bar logo and the tray read assets/icon.png first (upstream loadIcon / load_icon_from_asset),
  // and upstream .gitignore hides *.png and *svg: losing them silently brings the RustDesk logo back.
  test('brand app icons replace the RustDesk ones', () {
    expect(File('assets/icon.png').existsSync(), isTrue, reason: 'git add -f assets/icon.png');
    expect(File('assets/icon.svg').readAsStringSync(), contains('#A8EB16'));
    for (final ico in ['windows/runner/resources/app_icon.ico', '../res/icon.ico', '../res/tray-icon.ico']) {
      final b = File(ico).readAsBytesSync();
      // ICONDIR: reserved 0, type 1, then the image count; ours carry 16 px up to 64/256 px.
      expect([b[0], b[1], b[2], b[3]], [0, 0, 1, 0], reason: ico);
      expect(b[4] | (b[5] << 8), greaterThanOrEqualTo(6), reason: ico);
    }
  });
}
