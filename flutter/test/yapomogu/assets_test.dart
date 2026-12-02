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
}
