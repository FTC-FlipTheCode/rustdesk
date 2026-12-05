import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/yapomogu/updater.dart';

void main() {
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('ypupd'));
  tearDown(() async => dir.delete(recursive: true));

  test('no marker: nothing to report', () async {
    expect(await UpdateMarker(dir).outcome(105, DateTime.now()), isNull);
  });

  test('running the build the marker asked for: success, marker gone', () async {
    final m = UpdateMarker(dir);
    await m.write(105, DateTime(2026, 12, 5, 10));
    final r = await m.outcome(105, DateTime(2026, 12, 5, 10, 5));
    expect(r!.ok, isTrue);
    expect(r.build, 105);
    expect(await m.outcome(105, DateTime(2026, 12, 5, 11)), isNull);
  });

  test('still the old build long after: failure with the install log tail', () async {
    final m = UpdateMarker(dir);
    await m.write(105, DateTime(2026, 12, 5, 10));
    await File('${dir.path}${Platform.pathSeparator}update.log').writeAsString('${'line\n' * 10}exit=1603');
    expect(await m.outcome(104, DateTime(2026, 12, 5, 10, 10)), isNull); // the installer may still run
    final r = await m.outcome(104, DateTime(2026, 12, 5, 11));
    expect(r!.ok, isFalse);
    expect(r.error, contains('1603'));
    expect(r.log, endsWith('exit=1603'));
    expect(await m.outcome(104, DateTime(2026, 12, 5, 12)), isNull); // reported once
  });

  test('random pause before a download is 1-15 minutes', () {
    for (var i = 0; i < 50; i++) {
      final d = AgentUpdater.downloadDelay();
      expect(d.inSeconds, inInclusiveRange(60, 900));
    }
  });
}
