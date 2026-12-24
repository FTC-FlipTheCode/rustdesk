// Task 44: «Обновление компьютера» — is it time to replace or speed up the PC, in words the client
// understands. Pure: everything comes from the report script (sysinfo_collector.dart), so it is testable.
//
// Owner's rule (2026-12-23), strict: «Пора заменить» only for plain old hardware — older than
// [replaceAgeYears], or Windows 10 (out of support) on a processor Windows 11 does not take.
// HDD or little memory on a sound platform is «Можно заметно ускорить». A weak class (2 cores,
// Celeron, DDR3) alone is never told to the client: only its codes go to the panel for the manager.

const replaceAgeYears = 9;

/// What the processor's name tells: release year, Windows 11 support, entry class.
class CpuInfo {
  final int? year;
  final bool? win11; // null: not known
  final bool entry; // Celeron / Pentium / Athlon / A-series / Atom: budget class
  const CpuInfo({this.year, this.win11, this.entry = false});
}

int? _int(String? s) => s == null ? null : int.tryParse(s);

// Intel Core generation → year the generation reached offices.
const _intelGenYear = {1: 2010, 2: 2011, 3: 2012, 4: 2013, 5: 2015, 6: 2015, 7: 2017, 8: 2018, 9: 2019,
  10: 2020, 11: 2021, 12: 2022, 13: 2023, 14: 2024};

/// [name] is Win32_Processor.Name, e.g. "Intel(R) Core(TM) i5-4590 CPU @ 3.30GHz".
CpuInfo cpuInfo(String name) {
  // "AMD FX(tm)-8350" → "AMD FX-8350", "Intel(R) Core(TM) i5" → "Intel Core i5"
  final n = name.replaceAll(RegExp(r'\((R|TM|tm|r)\)-'), '-').replaceAll(RegExp(r'\((R|TM|tm|r)\)'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ').trim();
  RegExpMatch? m;

  // --- Intel Core Ultra / Core 3-5-7 (2023+) ---
  if (RegExp(r'Core Ultra', caseSensitive: false).hasMatch(n)) {
    final model = _int(RegExp(r'Ultra \d+ (\d)\d\d').firstMatch(n)?.group(1));
    return CpuInfo(year: model != null && model >= 2 ? 2024 : 2023, win11: true);
  }
  if (RegExp(r'Intel Core \d \d\d\d[A-Z]').hasMatch(n)) {
    return const CpuInfo(year: 2024, win11: true);
  }
  // --- Intel N-series: N100, N200, Core i3-N305 (2023, budget) ---
  if (n.contains('Intel') && RegExp(r'(\bProcessor |\bi3-)N\d{2,3}\b').hasMatch(n)) {
    return const CpuInfo(year: 2023, win11: true, entry: true);
  }
  // --- Intel Core i3/i5/i7/i9: generation from the model number ---
  if ((m = RegExp(r'\bi[3579]-?\s?(\d{3,5})', caseSensitive: false).firstMatch(n)) != null) {
    final digits = m!.group(1)!;
    final gen = digits.length == 3
        ? 1 // i5-650, i7-920
        : digits.length == 5 || digits.startsWith('1')
            ? int.parse(digits.substring(0, 2)) // i5-10400, i5-1135G7, i5-1235U
            : int.parse(digits[0]); // i5-4590, i7-8550U
    return CpuInfo(year: _intelGenYear[gen], win11: gen >= 8 && gen <= 14 ? true : gen < 8 ? false : null);
  }
  if (RegExp(r'Core ?2|Core Duo|Core Solo|Pentium ?(4|D|M)\b', caseSensitive: false).hasMatch(n)) {
    return const CpuInfo(year: 2008, win11: false, entry: true);
  }
  // --- Intel Pentium / Celeron ---
  if (RegExp(r'Pentium|Celeron', caseSensitive: false).hasMatch(n)) {
    int? year;
    if ((m = RegExp(r'\bG(\d)(\d)\d\d').firstMatch(n)) != null) {
      final a = int.parse(m!.group(1)!), b = int.parse(m.group(2)!);
      year = switch (a) {
        1 => 2013, // G1820
        3 => b == 9 ? 2015 : 2014, // G3258, Celeron G3900
        4 => b == 4 ? 2015 : b >= 9 ? 2018 : 2017, // G4400, G4560, Celeron G4900
        5 => b >= 9 ? 2020 : 2018, // G5400, Celeron G5905
        6 => b >= 9 ? 2022 : 2020, // G6400, Celeron G6900
        7 => 2022, // G7400
        _ => null,
      };
    } else if (RegExp(r'\bG\d\d\d\b').hasMatch(n) || RegExp(r'\bB\d\d\d\b').hasMatch(n)) {
      year = 2011; // G630, B820
    } else if ((m = RegExp(r'\b[JN](\d)\d\d\d\b').firstMatch(n)) != null) {
      year = switch (int.parse(m!.group(1)!)) { 1 || 2 => 2013, 3 => 2016, 4 => 2018, 5 => 2018, 6 => 2021, _ => null };
    } else if (RegExp(r'\b\d{4}U\b').hasMatch(n)) {
      year = RegExp(r'\b[78]\d{3}U\b').hasMatch(n) ? 2021 : 2014; // Pentium Gold 7505 / Celeron 1007U, 3205U
    }
    return CpuInfo(year: year, win11: year == null ? null : year >= 2018, entry: true);
  }
  if (RegExp(r'\bAtom\b').hasMatch(n)) return const CpuInfo(year: 2012, win11: false, entry: true);
  // --- Intel Xeon (servers and workstations) ---
  if (n.contains('Xeon')) {
    if ((m = RegExp(r'\bE[357]-\d{4}\w* v(\d)').firstMatch(n)) != null) {
      final v = int.parse(m!.group(1)!);
      final year = switch (v) { 2 => 2013, 3 => 2014, 4 => 2016, 5 => 2016, 6 => 2017, _ => 2013 };
      return CpuInfo(year: year, win11: false);
    }
    if (RegExp(r'\bE[357]-\d{4}\b').hasMatch(n) || RegExp(r'\b[XEWL]5\d{3}\b').hasMatch(n)) {
      return const CpuInfo(year: 2011, win11: false);
    }
    if ((m = RegExp(r'\bE-2(\d)\d\d').firstMatch(n)) != null) {
      return CpuInfo(year: switch (int.parse(m!.group(1)!)) { 1 => 2018, 2 => 2019, 3 => 2021, _ => 2023 }, win11: true);
    }
    if ((m = RegExp(r'(Bronze|Silver|Gold|Platinum) (\d)(\d)\d\d').firstMatch(n)) != null) {
      return CpuInfo(year: switch (int.parse(m!.group(3)!)) { 1 => 2017, 2 => 2019, 3 => 2021, _ => 2023 }, win11: true);
    }
    return const CpuInfo();
  }

  // --- AMD Ryzen ---
  if (RegExp(r'Ryzen AI', caseSensitive: false).hasMatch(n)) return const CpuInfo(year: 2024, win11: true);
  if ((m = RegExp(r'Ryzen (?:Threadripper )?(?:PRO )?\d? ?(?:PRO )?(\d)\d{3}', caseSensitive: false).firstMatch(n)) != null) {
    final series = int.parse(m!.group(1)!);
    final year = switch (series) { 1 => 2017, 2 => 2018, 3 => 2019, 4 => 2020, 5 => 2021, 6 => 2022, 7 => 2023, _ => 2024 };
    return CpuInfo(year: year, win11: series >= 2);
  }
  // --- AMD Athlon / A-series / FX / Phenom / E ---
  if (RegExp(r'Athlon', caseSensitive: false).hasMatch(n)) {
    if (RegExp(r'\b(200|220|240|300|320)GE\b').hasMatch(n)) return const CpuInfo(year: 2018, win11: true, entry: true);
    if (RegExp(r'\b3\d{3}[GU]\b|\b7\d{3}U\b').hasMatch(n)) return const CpuInfo(year: 2020, win11: true, entry: true);
    if (RegExp(r'II|64').hasMatch(n)) return const CpuInfo(year: 2009, win11: false, entry: true);
    return const CpuInfo(year: 2015, win11: false, entry: true); // Athlon X4 840, 5350
  }
  if ((m = RegExp(r'\bA(4|6|8|9|10|12)-(\d)\d{3}').firstMatch(n)) != null) {
    final year = switch (int.parse(m!.group(2)!)) { 3 => 2011, 4 => 2012, 5 || 6 => 2013, 7 => 2014, 8 => 2015, _ => 2016 };
    return CpuInfo(year: year, win11: false, entry: true);
  }
  if (RegExp(r'\bFX-\d{4}').hasMatch(n)) return const CpuInfo(year: 2012, win11: false);
  if (RegExp(r'Phenom|Sempron|Turion', caseSensitive: false).hasMatch(n)) return const CpuInfo(year: 2009, win11: false, entry: true);
  if (RegExp(r'\bE[12]?-\d{3,4}').hasMatch(n) && n.contains('AMD')) return const CpuInfo(year: 2012, win11: false, entry: true);
  return const CpuInfo();
}

class UpgradeReason {
  final String code;
  final String title;
  final String effect; // what it does to the work, in plain words
  const UpgradeReason(this.code, this.title, this.effect);
}

enum UpgradeLevel { fresh, upgrade, replace, unknown }

class UpgradeAssessment {
  final UpgradeLevel level;
  final String title;
  final String summary; // «Компьютеру около 11 лет · процессор 2015 года»
  final List<UpgradeReason> reasons; // what the client sees
  final List<String> benefits;
  final List<String> codes; // reasons + the manager-only weak-class codes
  final int? ageYears, cpuYear;
  final bool? win11Ok;
  final String? form; // laptop | desktop | aio
  const UpgradeAssessment({required this.level, required this.title, required this.summary, required this.reasons,
      required this.benefits, required this.codes, this.ageYears, this.cpuYear, this.win11Ok, this.form});

  String? get button => switch (level) {
        UpgradeLevel.replace => 'Подобрать новый компьютер',
        UpgradeLevel.upgrade => 'Ускорить этот компьютер',
        _ => null,
      };

  Map<String, dynamic> toBridgeJson() => {
        'level': level.name,
        'age_years': ageYears,
        'cpu_year': cpuYear,
        'win11_ok': win11Ok,
        'form': form,
        'codes': codes.take(20).toList(),
        'summary': summary.length > 300 ? summary.substring(0, 300) : summary,
      };
}

/// After «около»: genitive — «около 1 года», «около 4 лет», «около 21 года».
String _years(int n) => '$n ${n % 10 == 1 && n % 100 != 11 ? 'года' : 'лет'}';

double? _d(Object? v) => v is num ? v.toDouble() : double.tryParse('${v ?? ''}');
String _gb(double v) => v.toStringAsFixed(v < 10 && v != v.roundToDouble() ? 1 : 0).replaceAll('.', ',');

// Win32_SystemEnclosure.ChassisTypes → form factor.
String? _form(Object? chassis) {
  final c = chassis is num ? chassis.toInt() : int.tryParse('${chassis ?? ''}');
  if (c == null || c <= 2) return null;
  if (const {8, 9, 10, 11, 12, 14, 18, 21, 30, 31, 32}.contains(c)) return 'laptop';
  if (c == 13) return 'aio';
  return 'desktop';
}

/// [report] is the raw JSON object of the report script (sysinfo_collector.dart).
UpgradeAssessment assessUpgrade(Map<String, dynamic>? report, DateTime now) {
  final r = report ?? const <String, dynamic>{};
  final cpu = cpuInfo('${r['cpu'] ?? ''}');
  final bios = DateTime.tryParse('${r['bios_date'] ?? ''}');
  // A BIOS update moves its date later, so it can only make the PC look younger: fine for the strict rule.
  final year = cpu.year ?? (bios != null && bios.year >= 1995 && bios.year <= now.year ? bios.year : null);
  final age = year == null ? null : (now.year - year).clamp(0, 40);

  final os = '${r['os'] ?? ''}';
  final build = r['os_build'] is num ? (r['os_build'] as num).toInt() : int.tryParse(RegExp(r'10\.0\.(\d+)').firstMatch(os)?.group(1) ?? '');
  final isServer = os.contains('Server');
  final longTerm = RegExp(r'LTS[BC]|IoT').hasMatch(os);
  final oldWindows = !isServer && !longTerm && (RegExp(r'Windows (7|8)\b').hasMatch(os) || (build != null && build < 22000));

  final sysDisk = r['sys_disk'] is Map ? r['sys_disk'] as Map : const {};
  final isHdd = '${sysDisk['media'] ?? ''}'.toUpperCase() == 'HDD';
  final ram = _d(r['ram_total_gb']) ?? 0;
  final ramLow = ram > 0 && ram < 7.5;
  final slots = _d(r['ram_slots'])?.toInt(), modules = _d(r['ram_modules'])?.toInt();
  final freeSlot = slots != null && modules != null && slots > modules;
  final ramType = _d(r['ram_type'])?.toInt(); // SMBIOS: 24 DDR3, 26 DDR4, 34 DDR5
  final threads = _d(r['cpu_threads'])?.toInt() ?? _d(r['cpu_cores'])?.toInt();
  final form = _form(r['chassis']);

  final reasons = <UpgradeReason>[];
  final codes = <String>[];
  void reason(String code, String title, String effect) {
    reasons.add(UpgradeReason(code, title, effect));
    codes.add(code);
  }

  final tooOld = age != null && age >= replaceAgeYears;
  final noWin11 = cpu.win11 == false && oldWindows;
  if (tooOld) {
    reason('age_old', 'Компьютеру около ${_years(age)}',
        'Новые программы и сайты рассчитаны на более быстрые компьютеры, поэтому всё открывается медленнее. '
        'Детали изношены, и риск поломки растёт с каждым годом.');
  }
  if (noWin11) {
    reason('win11_cpu', 'Windows 11 на этот компьютер не установить',
        'Windows 10 с октября 2025 года не получает обновлений безопасности, а процессор этого компьютера '
        'Windows 11 не поддерживает. Защиты от новых вирусов не будет.');
  }
  if (isHdd) {
    reason('disk_hdd', 'Медленный жёсткий диск (HDD)',
        'Из-за него компьютер долго включается, а программы и файлы открываются с задержкой.');
  }
  if (ramLow) {
    reason('ram_low', 'Мало оперативной памяти: ${_gb(ram)} ГБ',
        'Когда открыто несколько программ или вкладок браузера, компьютер начинает тормозить и зависать.');
    if (freeSlot) codes.add('ram_slots');
  }
  // Manager-only: the weak class the client is not told about.
  if ((threads != null && threads > 0 && threads <= 2) || cpu.entry) codes.add('cpu_weak');
  if (ramType == 24) codes.add('ram_ddr3');

  final level = tooOld || noWin11
      ? UpgradeLevel.replace
      : isHdd || ramLow
          ? UpgradeLevel.upgrade
          : year == null && ram == 0 && sysDisk.isEmpty
              ? UpgradeLevel.unknown
              : UpgradeLevel.fresh;

  final summary = [
    if (age != null) age <= 1 ? 'Компьютер новый' : 'Компьютеру около ${_years(age)}',
    if (cpu.year != null) 'процессор ${cpu.year} года' else if (year != null) 'по дате BIOS',
  ].join(' · ');

  final title = switch (level) {
    UpgradeLevel.replace => 'Компьютер пора заменить',
    UpgradeLevel.upgrade => 'Компьютер можно заметно ускорить',
    UpgradeLevel.fresh => 'Компьютер в хорошей форме',
    UpgradeLevel.unknown => 'Не удалось определить возраст компьютера',
  };
  final benefits = switch (level) {
    UpgradeLevel.replace => [
        'Включение за 15–30 секунд, программы открываются сразу',
        'Windows 11 с обновлениями безопасности',
        'Подберём под ваши задачи и бюджет, перенесём файлы и программы',
      ],
    UpgradeLevel.upgrade => [
        if (isHdd) 'SSD вместо жёсткого диска: включение за 20–30 секунд вместо 1–2 минут',
        if (ramLow) 'Больше памяти: можно работать в нескольких программах без зависаний',
        'Файлы и программы останутся на месте',
      ],
    _ => const <String>[],
  };
  // The client sees what can be fixed; on a fresh PC there is nothing to tell.
  final shown = level == UpgradeLevel.fresh || level == UpgradeLevel.unknown ? const <UpgradeReason>[] : reasons;
  return UpgradeAssessment(
      level: level, title: title, summary: summary, reasons: shown, benefits: benefits, codes: codes,
      ageYears: age, cpuYear: cpu.year, win11Ok: cpu.win11, form: form);
}
