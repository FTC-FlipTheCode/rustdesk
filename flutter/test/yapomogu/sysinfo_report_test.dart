import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/yapomogu/sysinfo_collector.dart';

void main() {
  test('parseSysinfoReport keeps the bridge fields with numeric values', () {
    const raw = '{"hostname":"ROMASHKA-PC","os":"Microsoft Windows 10 Pro 10.0.19045",'
        '"cpu":"Intel(R) Core(TM) i5-10400 CPU @ 2.90GHz","cpu_cores":6,'
        '"ram_total_gb":15.9,"ram_used_gb":6.2,'
        '"disks":[{"name":"C","total_gb":237.9,"free_gb":30.1},{"name":"D","total_gb":931,"free_gb":800}],'
        '"ip":"192.168.1.47","last_boot":"2026-10-14T09:12:00","extra":"ignored"}';

    final r = parseSysinfoReport(raw)!;

    expect(r['hostname'], 'ROMASHKA-PC');
    expect(r['cpu_cores'], 6);
    expect(r['ram_total_gb'], 15.9);
    expect(r['disks'], [
      {'name': 'C', 'total_gb': 237.9, 'free_gb': 30.1},
      {'name': 'D', 'total_gb': 931.0, 'free_gb': 800.0},
    ]);
    expect(r.containsKey('extra'), isFalse);
  });

  test('parseSysinfoReport accepts a single disk object and rejects garbage', () {
    final r = parseSysinfoReport('{"hostname":"PC","disks":{"name":"C","total_gb":100,"free_gb":10}}')!;
    expect(r['disks'], [{'name': 'C', 'total_gb': 100.0, 'free_gb': 10.0}]);

    expect(parseSysinfoReport('not json'), isNull);
    expect(parseSysinfoReport(''), isNull);
  });

  group('sysInfoFromReport (page "Мой компьютер")', () {
    final now = DateTime(2026, 12, 5, 12);
    final report = parseSysinfoReport('{"hostname":"DESKTOP-M7OB86O","os":"Майкрософт Windows 10 Pro 10.0.19045",'
        '"cpu":"Intel(R) Xeon(R) CPU E5-2670 v3 @ 2.30GHz","ram_total_gb":15.8,"ram_used_gb":9.5,'
        '"disks":[{"name":"D","total_gb":931,"free_gb":800},{"name":"C","total_gb":238.4,"free_gb":34.2}],'
        '"ip":"26.114.10.22","last_boot":"2026-12-05T09:25:18"}');

    test('formats Russian text in Dart and reads the C: disk share', () {
      final s = sysInfoFromReport(report, '111257192', now);
      expect(s.ram, '9,5 ГБ из 15,8 ГБ');
      expect(s.disk, '34 ГБ из 238 ГБ (14% свободно)');
      expect(s.diskFreePercent, closeTo(0.1435, 0.001));
      expect(s.lastBoot, '05.12.2026 09:25');
      expect(s.os, 'Майкрософт Windows 10 Pro 10.0.19045');
    });

    test('14% free is "almost full", not the old 50% fallback "ok"', () {
      final s = sysInfoFromReport(report, 'id', now);
      final disk = s.health.firstWhere((h) => h.title.startsWith('Диск C'));
      expect(disk.severity, HealthSeverity.err);
      expect(disk.title, 'Диск C: почти заполнен');
      expect(s.health.map((h) => h.title), contains('Компьютер перезагружался недавно'));
    });

    test('long uptime is reported', () {
      final h = computeHealth(0.5, DateTime(2026, 11, 20), now);
      expect(h.map((i) => i.severity), [HealthSeverity.ok, HealthSeverity.warn]);
      expect(h.last.subtitle, 'Последняя перезагрузка 15 дн. назад');
    });

    test('no report: dashes and no made-up checks', () {
      final s = sysInfoFromReport(null, 'id', now);
      expect([s.computerName, s.ram, s.disk, s.lastBoot], ['—', '—', '—', '—']);
      expect(s.diskFreePercent, isNull);
      expect(s.health, isEmpty);
    });
  });
}
