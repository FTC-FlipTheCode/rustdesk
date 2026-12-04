import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/yapomogu/pc_assessment.dart';
import 'package:flutter_hbb/yapomogu/sysinfo_collector.dart';

void main() {
  final now = DateTime(2026, 12, 5, 12);
  Map<String, dynamic> pc(Map<String, dynamic> over) => {
        'os': 'Майкрософт Windows 11 Pro 10.0.26200', 'os_build': 26200,
        'cpu_threads': 8, 'cpu_load': 12, 'ram_total_gb': 16.0, 'ram_used_gb': 7.0,
        'disks': [{'name': 'C', 'total_gb': 476.0, 'free_gb': 300.0}],
        'sys_disk': {'media': 'SSD', 'bus': 'NVMe', 'health': 'Healthy'},
        'last_boot': '2026-12-04T08:00:00', 'last_update': '2026-11-20T00:00:00',
        'antivirus': [{'name': 'Windows Defender', 'state': 397568}], // 0x61100: on, up to date
        'startup_count': 6,
        ...over,
      };
  List<String> titles(PcAssessment a) => a.items.map((i) => i.title).toList();

  test('a healthy modern PC: good, high performance, only good news', () {
    final a = assessPc(pc({}), now);
    expect(a.verdict, 'Хорошее');
    expect(a.performance, 'Высокая');
    expect(a.performanceDetails, '8 потоков · 16 ГБ ОЗУ · SSD');
    expect(a.items.every((i) => i.severity == HealthSeverity.ok), isTrue, reason: '${titles(a)}');
    expect(titles(a), containsAll(['Windows поддерживается', 'Антивирус включён', 'Оперативной памяти достаточно']));
  });

  test('an old office PC: Windows 10, HDD, 4 GB, no updates - needs attention, problems first', () {
    final a = assessPc(pc({
      'os': 'Майкрософт Windows 10 Pro 10.0.19045', 'os_build': 19045,
      'cpu_threads': 2, 'ram_total_gb': 3.9, 'ram_used_gb': 3.0,
      'sys_disk': {'media': 'HDD', 'bus': 'SATA', 'health': 'Healthy'},
      'last_update': '2026-06-01T00:00:00', 'startup_count': 22,
    }), now);
    expect(a.verdict, 'Требует внимания');
    expect(a.performance, 'Низкая');
    expect(a.performanceDetails, '2 потока · 3,9 ГБ ОЗУ · HDD');
    expect(a.items.first.severity, HealthSeverity.err);
    expect(titles(a), containsAll([
      'Windows 10 больше не получает обновлений безопасности',
      'Система стоит на жёстком диске (HDD)',
      'Оперативной памяти немного: 3,9 ГБ',
      'Слабый процессор: 2 потока',
      'Много программ в автозагрузке: 22',
    ]));
    expect(titles(a).any((t) => t.startsWith('Обновления Windows не устанавливались')), isTrue);
    final hdd = a.items.firstWhere((i) => i.title.contains('HDD'));
    expect(hdd.subtitle, contains('SSD'));
  });

  test('antivirus off, out of date, or missing; unknown on Windows Server', () {
    expect(titles(assessPc(pc({'antivirus': [{'name': 'Kaspersky', 'state': 262144}]}), now)), contains('Антивирус выключен'));
    expect(titles(assessPc(pc({'antivirus': [{'name': 'Defender', 'state': 397584}]}), now)), contains('Базы антивируса устарели'));
    expect(titles(assessPc(pc({'antivirus': []}), now)), contains('Антивирус не найден'));
    // a single product unwrapped by ConvertTo-Json
    expect(titles(assessPc(pc({'antivirus': {'name': 'Defender', 'state': 397568}}), now)), contains('Антивирус включён'));
    // Windows Server: SecurityCenter2 is missing or empty (seen on the build host: []) - no antivirus/OS verdict
    for (final av in [null, <Map>[]]) {
      final server = assessPc(pc({'os': 'Майкрософт Windows Server 2025 Standard 10.0.26100', 'antivirus': av}), now);
      expect(titles(server).where((t) => t.contains('Антивирус') || t.contains('Windows поддерживается')), isEmpty);
    }
  });

  test('failing disk is an error even on an SSD; memory almost full is a warning', () {
    final a = assessPc(pc({'sys_disk': {'media': 'SSD', 'health': 'Warning'}, 'ram_used_gb': 15.2}), now);
    expect(a.items.first.title, 'Системный диск сообщает о неисправности');
    expect(titles(a), contains('Память почти вся занята'));
  });

  test('nothing known: no verdict noise, no performance', () {
    final a = assessPc(null, now);
    expect(a.items, isEmpty);
    expect(a.performance, isNull);
    expect(a.verdict, 'Хорошее');
  });

  test('Windows 10 LTSC keeps its support: no end-of-support error', () {
    final a = assessPc(pc({'os': 'Майкрософт Windows 10 Корпоративная LTSC 10.0.19044', 'os_build': 19044}), now);
    expect(titles(a).where((t) => t.contains('Windows 10')), isEmpty);
  });

  test('a single disk sent as an object (ConvertTo-Json) still gets the space check', () {
    final a = assessPc(pc({'disks': {'name': 'C', 'total_gb': 100.0, 'free_gb': 5.0}}), now);
    expect(titles(a), contains('Диск C: почти заполнен'));
  });

  test('bridge payload: verdict/performance codes and every item with a stable code', () {
    final a = assessPc(pc({'os': 'Майкрософт Windows 10 Pro 10.0.19045', 'os_build': 19045,
        'sys_disk': {'media': 'HDD', 'health': 'Healthy'}}), now);
    final j = a.toBridgeJson(DateTime.utc(2026, 12, 5, 9, 30));
    expect(j['verdict'], 'attention');
    expect(j['performance'], 'medium');
    expect(j['checked_at'], '2026-12-05T09:30:00.000Z');
    final items = (j['items'] as List).cast<Map<String, dynamic>>();
    expect(items.first, {'code': 'os_eol', 'severity': 'err', 'title': 'Windows 10 больше не получает обновлений безопасности',
        'subtitle': startsWith('Поддержка закончилась')});
    expect(items.map((i) => i['code']), containsAll(['disk_hdd', 'av_ok', 'ram_ok', 'disk_ok', 'reboot_ok', 'updates_ok']));
    expect(items.every((i) => (i['code'] as String).isNotEmpty), isTrue);
    expect(assessPc(pc({}), now).toBridgeJson(now)['verdict'], 'good');
  });
}
