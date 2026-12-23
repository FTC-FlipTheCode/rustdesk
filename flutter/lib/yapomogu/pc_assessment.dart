import 'pc_upgrade.dart';
import 'sysinfo_collector.dart' show HealthItem, HealthSeverity, computeHealth;

/// Overall state of the PC for the "Мой компьютер" page: a verdict, how fast the machine is and
/// what to do about it. Pure: everything comes from the PowerShell report, so it is testable.
class PcAssessment {
  final HealthSeverity worst;
  final String? performance; // Высокая / Средняя / Низкая, null when nothing is known
  final String performanceDetails; // "8 потоков · 16 ГБ ОЗУ · SSD"
  final List<HealthItem> items; // problems first, then the good news
  final UpgradeAssessment? upgrade; // task 44: replace / speed up / fine
  const PcAssessment({required this.worst, required this.performance, required this.performanceDetails, required this.items,
      this.upgrade});

  /// Body of POST /api/device/{id}/health (bridge stores it, the panel shows and filters by code).
  Map<String, dynamic> toBridgeJson(DateTime now) => {
        'verdict': switch (worst) { HealthSeverity.err => 'attention', HealthSeverity.warn => 'fair', _ => 'good' },
        'performance': switch (performance) { 'Высокая' => 'high', 'Средняя' => 'medium', 'Низкая' => 'low', _ => null },
        'performance_details': performanceDetails,
        'items': items.take(30).map((i) => i.toJson()).toList(),
        'checked_at': now.toUtc().toIso8601String(),
        if (upgrade != null) 'upgrade': upgrade!.toBridgeJson(),
      };

  /// «Обслуживание» on the page: what the technician fixes. What the «Обновление компьютера» block already
  /// says (HDD, memory, weak processor, Windows 11 that will not install) is not repeated there.
  List<HealthItem> get maintenance {
    final shown = upgrade?.level == UpgradeLevel.replace || upgrade?.level == UpgradeLevel.upgrade;
    if (!shown) return items;
    final noWin11 = upgrade!.codes.contains('win11_cpu');
    return items.where((i) => !const {'disk_hdd', 'ram_small', 'cpu_weak'}.contains(i.code)
        && !(noWin11 && i.code == 'os_eol')).toList();
  }

  /// Verdict of [maintenance] only (the page badge); the bridge keeps the verdict of all items.
  HealthSeverity get maintenanceWorst {
    const order = [HealthSeverity.err, HealthSeverity.warn, HealthSeverity.info];
    for (final s in order) {
      if (maintenance.any((i) => i.severity == s)) return s;
    }
    return HealthSeverity.ok;
  }

  String get maintenanceVerdict => switch (maintenanceWorst) {
        HealthSeverity.err => 'Требует внимания',
        HealthSeverity.warn => 'Удовлетворительное',
        _ => 'Хорошее',
      };

  String get verdict => switch (worst) {
        HealthSeverity.err => 'Требует внимания',
        HealthSeverity.warn => 'Удовлетворительное',
        _ => 'Хорошее',
      };
}

double? _d(Object? v) => v is num ? v.toDouble() : double.tryParse('${v ?? ''}');
int? _i(Object? v) => v is num ? v.toInt() : int.tryParse('${v ?? ''}');
String _s(Object? v) => (v ?? '').toString().trim();
String _gb(double v) => v.toStringAsFixed(v < 10 ? 1 : 0).replaceAll('.', ',');

/// [report] is the raw JSON object of the report script (yapomogu/sysinfo_collector.dart).
PcAssessment assessPc(Map<String, dynamic>? report, DateTime now) {
  final r = report ?? const <String, dynamic>{};
  final items = <HealthItem>[];
  void add(String code, HealthSeverity s, String title, [String? sub]) =>
      items.add(HealthItem(code: code, severity: s, title: title, subtitle: sub));

  // --- Windows version (support ended / old feature update) ---
  final os = _s(r['os']);
  final build = _i(r['os_build']) ?? _i(RegExp(r'10\.0\.(\d+)').firstMatch(os)?.group(1));
  final isServer = os.contains('Server');
  // LTSC/LTSB/IoT editions of Windows 10 keep their own, longer support: no verdict for them.
  final isLongTerm = RegExp(r'LTS[BC]|IoT').hasMatch(os);
  if (os.isNotEmpty && !isServer && !isLongTerm) {
    if (RegExp(r'Windows (7|8)\b').hasMatch(os)) {
      add('os_eol', HealthSeverity.err, 'Windows устарела и не защищена',
          'Эта версия давно не получает обновлений безопасности. Нужен переход на Windows 11 или замена компьютера — обратитесь к нам.');
    } else if (build != null && build < 22000) {
      add('os_eol', HealthSeverity.err, 'Windows 10 больше не получает обновлений безопасности',
          'Поддержка закончилась 14 октября 2025 года. Рекомендуем перейти на Windows 11 — техник проверит, подходит ли компьютер.');
    } else if (build != null && build < 26100) {
      add('os_old', HealthSeverity.warn, 'Установлена устаревшая версия Windows 11',
          'Установите последнее обновление в «Центре обновления Windows» или обратитесь к нам.');
    } else if (build != null) {
      add('os_ok', HealthSeverity.ok, 'Windows поддерживается');
    }
  }

  // --- Windows updates ---
  final lastUpdate = DateTime.tryParse(_s(r['last_update']));
  if (lastUpdate != null) {
    final days = now.difference(lastUpdate).inDays;
    if (days > 60) {
      add('updates_old', HealthSeverity.warn, 'Обновления Windows не устанавливались $days дн.',
          'Откройте «Центр обновления Windows» и установите обновления, или обратитесь к нам.');
    } else {
      add('updates_ok', HealthSeverity.ok, 'Обновления Windows устанавливаются');
    }
  }

  // --- antivirus (Security Center; on Windows Server it is absent or empty, so no check there) ---
  final avRaw = isServer ? null : r['antivirus'];
  final av = avRaw is Map ? [avRaw] : avRaw; // ConvertTo-Json may unwrap a one-product array
  if (av is List) {
    final products = av.whereType<Map>().toList();
    // productState: 0x1000 = real-time protection on, 0x10 = signatures out of date
    final on = products.where((p) => ((_i(p['state']) ?? 0) & 0x1000) != 0).toList();
    if (products.isEmpty) {
      add('av_missing', HealthSeverity.err, 'Антивирус не найден', 'Компьютер не защищён. Обратитесь к нам — поможем установить защиту.');
    } else if (on.isEmpty) {
      add('av_off', HealthSeverity.err, 'Антивирус выключен', '${_s(products.first['name'])}: защита в реальном времени отключена. Включите её или обратитесь к нам.');
    } else if (on.every((p) => ((_i(p['state']) ?? 0) & 0x10) != 0)) {
      add('av_outdated', HealthSeverity.warn, 'Базы антивируса устарели', '${_s(on.first['name'])}: запустите обновление баз или обратитесь к нам.');
    } else {
      add('av_ok', HealthSeverity.ok, 'Антивирус включён', _s(on.first['name']));
    }
  }

  // --- system disk: health and type ---
  final sysDisk = r['sys_disk'] is Map ? r['sys_disk'] as Map : const {};
  final media = _s(sysDisk['media']).toUpperCase();
  final bus = _s(sysDisk['bus']).toUpperCase();
  final health = _s(sysDisk['health']);
  final isSsd = media == 'SSD' || bus == 'NVME';
  final isHdd = media == 'HDD';
  if (health.isNotEmpty && health.toLowerCase() != 'healthy') {
    add('disk_failing', HealthSeverity.err, 'Системный диск сообщает о неисправности',
        'Сохраните важные файлы и обратитесь к нам: диск может отказать.');
  }
  if (isHdd) {
    add('disk_hdd', HealthSeverity.warn, 'Система стоит на жёстком диске (HDD)',
        'Замена на SSD ускорит включение и работу программ в несколько раз — это самое заметное улучшение.');
  }

  // --- disk space and last reboot (the original checks) ---
  final dr = r['disks']; // ConvertTo-Json gives a single disk as an object, not a list
  final disks = (dr is List ? dr : dr is Map ? [dr] : const []).whereType<Map>();
  final c = disks.firstWhere((d) => '${d['name']}'.toUpperCase() == 'C', orElse: () => const {});
  final total = _d(c['total_gb']) ?? 0, free = _d(c['free_gb']) ?? 0;
  final freeShare = total > 0 ? (free / total).clamp(0.0, 1.0).toDouble() : null;
  final boot = DateTime.tryParse(_s(r['last_boot']));
  for (final h in computeHealth(freeShare, boot, now)) {
    final sub = switch (h.title) {
      'Диск C: почти заполнен' || 'Диск C: заканчивается место' =>
        'Свободно ${_gb(free)} ГБ. Удалите ненужные файлы или обратитесь к нам — поможем почистить.',
      'Давно не перезагружался' => '${h.subtitle}. Перезагрузите компьютер — это устраняет многие замедления.',
      _ => h.subtitle,
    };
    items.add(HealthItem(code: h.code, severity: h.severity, title: h.title, subtitle: sub));
  }

  // --- memory ---
  final ramTotal = _d(r['ram_total_gb']) ?? 0, ramUsed = _d(r['ram_used_gb']) ?? 0;
  if (ramTotal > 0) {
    if (ramTotal < 3.5) {
      add('ram_small', HealthSeverity.err, 'Мало оперативной памяти: ${_gb(ramTotal)} ГБ', 'Для работы нужно хотя бы 8 ГБ — рекомендуем добавить память.');
    } else if (ramTotal < 7.5) {
      add('ram_small', HealthSeverity.warn, 'Оперативной памяти немного: ${_gb(ramTotal)} ГБ', 'Рекомендуем добавить память до 8–16 ГБ: компьютер будет меньше тормозить.');
    } else if (ramUsed / ramTotal > 0.9) {
      add('ram_busy', HealthSeverity.warn, 'Память почти вся занята', 'Закройте лишние программы и вкладки браузера или перезагрузите компьютер.');
    } else {
      add('ram_ok', HealthSeverity.ok, 'Оперативной памяти достаточно');
    }
  }

  // --- processor ---
  final threads = _i(r['cpu_threads']) ?? _i(r['cpu_cores']);
  final load = _i(r['cpu_load']);
  if (threads != null && threads > 0 && threads < 4) {
    add('cpu_weak', HealthSeverity.warn, 'Слабый процессор: $threads ${threads == 1 ? 'поток' : 'потока'}',
        'Современным программам тесно. Если компьютер тормозит — стоит подумать о замене.');
  }
  if (load != null && load >= 85) {
    add('cpu_busy', HealthSeverity.info, 'Процессор сейчас сильно загружен ($load%)',
        'Если компьютер тормозит — закройте лишние программы или перезагрузите его.');
  }

  // --- startup programs ---
  final startup = _i(r['startup_count']);
  if (startup != null && startup > 15) {
    add('startup_many', HealthSeverity.info, 'Много программ в автозагрузке: $startup', 'Они замедляют включение компьютера — техник может отключить лишние.');
  }

  // --- performance class: threads, memory, disk ---
  final parts = <String>[];
  var score = 0, known = 0;
  if (threads != null && threads > 0) {
    known++;
    score += threads >= 8 ? 2 : threads >= 4 ? 1 : 0;
    parts.add('$threads ${threads % 10 == 1 && threads % 100 != 11 ? 'поток' : (threads % 10 >= 2 && threads % 10 <= 4 && (threads % 100 < 12 || threads % 100 > 14)) ? 'потока' : 'потоков'}');
  }
  if (ramTotal > 0) {
    known++;
    score += ramTotal >= 15 ? 2 : ramTotal >= 7.5 ? 1 : 0;
    parts.add('${_gb(ramTotal)} ГБ ОЗУ');
  }
  if (isSsd || isHdd) {
    known++;
    score += isSsd ? 2 : 0;
    parts.add(isSsd ? 'SSD' : 'HDD');
  }
  String? performance;
  if (known > 0) {
    final share = score / (known * 2);
    performance = share >= 0.75 ? 'Высокая' : share >= 0.4 ? 'Средняя' : 'Низкая';
  }

  const order = [HealthSeverity.err, HealthSeverity.warn, HealthSeverity.info, HealthSeverity.ok];
  items.sort((a, b) => order.indexOf(a.severity).compareTo(order.indexOf(b.severity)));
  final worst = items.isEmpty ? HealthSeverity.ok : items.first.severity;
  return PcAssessment(worst: worst, performance: performance, performanceDetails: parts.join(' · '), items: items,
      upgrade: report == null ? null : assessUpgrade(r, now));
}
