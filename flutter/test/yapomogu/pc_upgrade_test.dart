import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/yapomogu/pc_assessment.dart';
import 'package:flutter_hbb/yapomogu/pc_upgrade.dart';

void main() {
  final now = DateTime(2026, 12, 23, 12);

  group('processor year and Windows 11 support from the name', () {
    const cases = <String, (int?, bool?)>{
      'Intel(R) Core(TM) i5-4590 CPU @ 3.30GHz': (2013, false),
      'Intel(R) Core(TM) i3-2120 CPU @ 3.30GHz': (2011, false),
      'Intel(R) Core(TM) i7 CPU         920  @ 2.67GHz': (null, null), // gen 1 desktop name without "i7-"
      'Intel(R) Core(TM) i5 CPU       650  @ 3.20GHz': (null, null),
      'Intel(R) Core(TM) i5-650 CPU @ 3.20GHz': (2010, false),
      'Intel(R) Core(TM) i7-7700HQ CPU @ 2.80GHz': (2017, false),
      'Intel(R) Core(TM) i5-8250U CPU @ 1.60GHz': (2018, true),
      'Intel(R) Core(TM) i5-9400F CPU @ 2.90GHz': (2019, true),
      'Intel(R) Core(TM) i5-10400 CPU @ 2.90GHz': (2020, true),
      'Intel(R) Core(TM) i5-1035G1 CPU @ 1.00GHz': (2020, true),
      '11th Gen Intel(R) Core(TM) i5-1135G7 @ 2.40GHz': (2021, true),
      '12th Gen Intel(R) Core(TM) i5-1235U': (2022, true),
      '12th Gen Intel(R) Core(TM) i5-12400': (2022, true),
      '13th Gen Intel(R) Core(TM) i7-13700K': (2023, true),
      'Intel(R) Core(TM) i5-14400F': (2024, true),
      'Intel(R) Core(TM) Ultra 5 125H': (2023, true),
      'Intel(R) Core(TM) Ultra 7 255H': (2024, true),
      'Intel(R) Core(TM) 5 120U': (2024, true),
      'Intel(R) Core(TM)2 Duo CPU     E8400  @ 3.00GHz': (2008, false),
      'Intel(R) Pentium(R) CPU G4560 @ 3.50GHz': (2017, false),
      'Intel(R) Pentium(R) Gold G5400 CPU @ 3.70GHz': (2018, true),
      'Intel(R) Pentium(R) CPU G3220 @ 3.00GHz': (2014, false),
      'Intel(R) Pentium(R) CPU G630 @ 2.70GHz': (2011, false),
      'Intel(R) Celeron(R) CPU G1820 @ 2.70GHz': (2013, false),
      'Intel(R) Celeron(R) CPU J1900 @ 1.99GHz': (2013, false),
      'Intel(R) Celeron(R) N4020 CPU @ 1.10GHz': (2018, true),
      'Intel(R) Celeron(R) N5105 @ 2.00GHz': (2018, true),
      'Intel(R) Processor N100': (2023, true),
      'Intel(R) Core(TM) i3-N305': (2023, true),
      'Intel(R) Xeon(R) CPU E5-2670 v3 @ 2.30GHz': (2014, false),
      'Intel(R) Xeon(R) E-2224 CPU @ 3.40GHz': (2019, true),
      'AMD Ryzen 5 1600 Six-Core Processor': (2017, false),
      'AMD Ryzen 5 2600 Six-Core Processor': (2018, true),
      'AMD Ryzen 5 3600 6-Core Processor': (2019, true),
      'AMD Ryzen 3 3200U with Radeon Vega Mobile Gfx': (2019, true),
      'AMD Ryzen 7 PRO 4750U with Radeon Graphics': (2020, true),
      'AMD Ryzen 5 5600G with Radeon Graphics': (2021, true),
      'AMD Ryzen 7 7735HS with Radeon Graphics': (2023, true),
      'AMD Ryzen AI 9 HX 370 w/ Radeon 890M': (2024, true),
      'AMD Athlon Silver 3050U with Radeon Graphics': (2020, true),
      'AMD Athlon 200GE with Radeon Vega Graphics': (2018, true),
      'AMD Athlon(tm) II X2 250 Processor': (2009, false),
      'AMD A6-9225 RADEON R4, 5 COMPUTE CORES 2C+3G': (2016, false),
      'AMD A10-7850K Radeon R7, 12 Compute Cores 4C+8G': (2014, false),
      'AMD FX(tm)-8350 Eight-Core Processor': (2012, false),
      'AMD E1-2100 APU with Radeon(TM) HD Graphics': (2012, false),
      'Some Virtual CPU': (null, null),
      '': (null, null),
    };
    cases.forEach((name, expected) {
      test(name.isEmpty ? '(empty)' : name, () {
        final c = cpuInfo(name);
        expect((c.year, c.win11), expected);
      });
    });

    test('budget class is marked for the manager', () {
      expect(cpuInfo('Intel(R) Celeron(R) N4020 CPU @ 1.10GHz').entry, isTrue);
      expect(cpuInfo('AMD Athlon Silver 3050U with Radeon Graphics').entry, isTrue);
      expect(cpuInfo('Intel(R) Core(TM) i5-10400 CPU @ 2.90GHz').entry, isFalse);
    });
  });

  Map<String, dynamic> pc(Map<String, dynamic> over) => {
        'os': 'Майкрософт Windows 11 Pro 10.0.26200', 'os_build': 26200,
        'cpu': '12th Gen Intel(R) Core(TM) i5-12400', 'cpu_threads': 12,
        'ram_total_gb': 16.0, 'ram_used_gb': 7.0, 'ram_type': 26, 'ram_modules': 2, 'ram_slots': 2,
        'sys_disk': {'media': 'SSD', 'bus': 'NVMe', 'health': 'Healthy'},
        'bios_date': '2022-08-10T00:00:00', 'chassis': 3,
        ...over,
      };
  const win10 = {'os': 'Майкрософт Windows 10 Pro 10.0.19045', 'os_build': 19045};

  test('a modern PC: in good shape, nothing to offer, no button', () {
    final u = assessUpgrade(pc({}), now);
    expect(u.level, UpgradeLevel.fresh);
    expect(u.title, 'Компьютер в хорошей форме');
    expect(u.summary, 'Компьютеру около 4 лет · процессор 2022 года');
    expect(u.reasons, isEmpty);
    expect(u.button, isNull);
    expect(u.form, 'desktop');
  });

  test('older than 9 years: time to replace, even on Windows 11', () {
    final u = assessUpgrade(pc({'cpu': 'Intel(R) Core(TM) i5-4590 CPU @ 3.30GHz'}), now);
    expect(u.level, UpgradeLevel.replace);
    expect(u.ageYears, 13);
    expect(u.title, 'Компьютер пора заменить');
    expect(u.reasons.first.title, 'Компьютеру около 13 лет');
    expect(u.button, 'Подобрать новый компьютер');
    expect(u.benefits, isNotEmpty);
  });

  test('exactly at the border: 9 years replace, 8 years not', () {
    // Ryzen 1000 (2017) is 9 years old in 2026; Ryzen 2000 (2018) supports Windows 11 and is 8.
    expect(assessUpgrade(pc({'cpu': 'AMD Ryzen 5 1600 Six-Core Processor'}), now).level, UpgradeLevel.replace);
    expect(assessUpgrade(pc({'cpu': 'AMD Ryzen 5 2600 Six-Core Processor'}), now).level, UpgradeLevel.fresh);
  });

  test('Windows 10 on a processor Windows 11 does not take: replace, though younger than 9', () {
    final u = assessUpgrade(pc({...win10, 'cpu': 'Intel(R) Core(TM) i7-7700HQ CPU @ 2.80GHz', 'chassis': 10}), now);
    expect(u.ageYears, 9 - 0); // 2017
    expect(u.codes, contains('win11_cpu'));
    expect(u.level, UpgradeLevel.replace);
    expect(u.form, 'laptop');

    final g7 = assessUpgrade(pc({...win10, 'cpu': 'Intel(R) Pentium(R) CPU G4560 @ 3.50GHz'}), DateTime(2025, 1, 1));
    expect(g7.ageYears, 8);
    expect(g7.codes, ['win11_cpu', 'cpu_weak']);
    expect(g7.level, UpgradeLevel.replace);
  });

  test('Windows 11 put on an unsupported processor, younger than 9: not replace', () {
    final u = assessUpgrade(pc({'cpu': 'Intel(R) Core(TM) i7-7700HQ CPU @ 2.80GHz'}), DateTime(2025, 1, 1));
    expect(u.codes, isNot(contains('win11_cpu')));
    expect(u.level, UpgradeLevel.fresh);
  });

  test('Windows 10 on a processor that takes Windows 11: not replace (the free upgrade is maintenance)', () {
    expect(assessUpgrade(pc(win10), now).level, UpgradeLevel.fresh);
  });

  test('LTSC and Windows Server are not told to replace for Windows reasons', () {
    for (final os in ['Майкрософт Windows 10 Корпоративная LTSC 10.0.19044', 'Microsoft Windows Server 2016 Standard 10.0.14393']) {
      final u = assessUpgrade(pc({'os': os, 'os_build': 19044, 'cpu': 'Intel(R) Core(TM) i5-7500 CPU @ 3.40GHz'}), DateTime(2025, 1, 1));
      expect(u.codes, isNot(contains('win11_cpu')), reason: os);
    }
  });

  test('HDD and 4 GB on a sound platform: speed up, what it gives, no age reason', () {
    final u = assessUpgrade(pc({
      'cpu': 'Intel(R) Core(TM) i5-10400 CPU @ 2.90GHz', 'ram_total_gb': 3.9, 'ram_modules': 1, 'ram_slots': 2,
      'sys_disk': {'media': 'HDD', 'bus': 'SATA', 'health': 'Healthy'},
    }), now);
    expect(u.level, UpgradeLevel.upgrade);
    expect(u.title, 'Компьютер можно заметно ускорить');
    expect(u.button, 'Ускорить этот компьютер');
    expect(u.reasons.map((r) => r.code), ['disk_hdd', 'ram_low']);
    expect(u.reasons[1].title, 'Мало оперативной памяти: 3,9 ГБ');
    expect(u.codes, containsAll(['disk_hdd', 'ram_low', 'ram_slots']));
    expect(u.benefits.first, contains('SSD'));
  });

  test('weak class alone is not told to the client, only coded for the manager', () {
    final u = assessUpgrade(pc({'cpu': 'Intel(R) Celeron(R) N5105 @ 2.00GHz', 'cpu_threads': 4, 'ram_type': 24}), now);
    expect(u.level, UpgradeLevel.fresh);
    expect(u.reasons, isEmpty);
    expect(u.codes, containsAll(['cpu_weak', 'ram_ddr3']));
  });

  test('unknown processor: the BIOS date tells the age', () {
    final u = assessUpgrade(pc({'cpu': 'Some Virtual CPU', 'bios_date': '2014-05-01T00:00:00'}), now);
    expect(u.cpuYear, isNull);
    expect(u.ageYears, 12);
    expect(u.summary, 'Компьютеру около 12 лет · по дате BIOS');
    expect(u.level, UpgradeLevel.replace);
  });

  test('nothing known: unknown, no block', () {
    final u = assessUpgrade(const {}, now);
    expect(u.level, UpgradeLevel.unknown);
    expect(u.button, isNull);
  });

  test('bridge JSON matches the bridge model', () {
    final j = assessUpgrade(pc({...win10, 'cpu': 'Intel(R) Core(TM) i5-4590 CPU @ 3.30GHz'}), now).toBridgeJson();
    expect(j['level'], 'replace');
    expect(j['age_years'], 13);
    expect(j['cpu_year'], 2013);
    expect(j['win11_ok'], false);
    expect(j['form'], 'desktop');
    expect(j['codes'], ['age_old', 'win11_cpu']);
    expect((j['summary'] as String).length, lessThanOrEqualTo(300));
  });

  test('the health report carries the upgrade block; the page hides what the block already says', () {
    final a = assessPc(pc({
      ...win10, 'cpu': 'Intel(R) Core(TM) i5-4590 CPU @ 3.30GHz', 'cpu_threads': 4, 'ram_total_gb': 4.0, 'ram_used_gb': 2.0,
      'sys_disk': {'media': 'HDD', 'bus': 'SATA', 'health': 'Healthy'},
      'disks': [{'name': 'C', 'total_gb': 465.0, 'free_gb': 300.0}],
      'last_boot': '2026-12-22T08:00:00',
    }), now);
    expect(a.toBridgeJson(now)['upgrade']['level'], 'replace');
    final codes = a.items.map((i) => i.code).toSet();
    expect(codes, containsAll(['os_eol', 'disk_hdd', 'ram_small'])); // the panel still filters by them
    final shown = a.maintenance.map((i) => i.code).toSet();
    expect(shown.intersection({'os_eol', 'disk_hdd', 'ram_small', 'cpu_weak'}), isEmpty);
    expect(shown, contains('disk_ok'));
  });

  test('no report: no upgrade block in the health report', () {
    expect(assessPc(null, now).toBridgeJson(now).containsKey('upgrade'), isFalse);
  });
}
