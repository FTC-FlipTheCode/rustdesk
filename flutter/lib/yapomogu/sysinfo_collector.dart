import 'dart:convert';
import 'dart:io';

import 'pc_assessment.dart';

// One PowerShell call, UTF-8 JSON, numbers not formatted text: what the bridge stores
// (parseSysinfoReport picks its fields) plus what the "Мой компьютер" check needs (pc_assessment.dart).
// Every extra probe is in try/catch: a missing module or namespace (e.g. SecurityCenter2 on
// Windows Server) leaves that field null and its check out, never the whole report.
const _reportScript = r'''
$extras = '__EXTRAS__' -eq 'yes'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$cs  = Get-CimInstance Win32_ComputerSystem
$os  = Get-CimInstance Win32_OperatingSystem
$cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
$disks = @(Get-CimInstance Win32_LogicalDisk -Filter "DriveType=3" | ForEach-Object {
  [pscustomobject]@{ name = $_.DeviceID.TrimEnd(':'); total_gb = [math]::Round($_.Size / 1GB, 1); free_gb = [math]::Round($_.FreeSpace / 1GB, 1) } })
$threads = $null; $sysDisk = $null; $lastUpdate = $null; $av = $null; $startup = $null
$biosDate = $null; $chassis = $null; $ramType = $null; $ramModules = $null; $ramSlots = $null
if ($extras) {
$threads = [int](Get-CimInstance Win32_Processor | Measure-Object NumberOfLogicalProcessors -Sum).Sum
try {
  # Storage CIM classes directly: the Get-Partition/Get-PhysicalDisk cmdlets cost ~3 s to load.
  $ns = 'root/Microsoft/Windows/Storage'
  $part = Get-CimInstance -Namespace $ns -ClassName MSFT_Partition -Filter "DriveLetter='C'" -ErrorAction Stop | Select-Object -First 1
  $pd = Get-CimInstance -Namespace $ns -ClassName MSFT_PhysicalDisk -Filter "DeviceId='$($part.DiskNumber)'" -ErrorAction Stop | Select-Object -First 1
  if ($pd) {
    $media = @{ 3 = 'HDD'; 4 = 'SSD'; 5 = 'SCM' }[[int]$pd.MediaType]
    $bus = @{ 11 = 'SATA'; 17 = 'NVMe'; 7 = 'USB'; 8 = 'RAID'; 10 = 'SAS' }[[int]$pd.BusType]
    $health = @{ 0 = 'Healthy'; 1 = 'Warning'; 2 = 'Unhealthy' }[[int]$pd.HealthStatus]
    $sysDisk = [pscustomobject]@{ media = "$media"; bus = "$bus"; health = "$health" }
  }
} catch {}
try {
  $hf = Get-HotFix -ErrorAction Stop | Where-Object { $_.InstalledOn } | Sort-Object InstalledOn -Descending | Select-Object -First 1
  if ($hf) { $lastUpdate = $hf.InstalledOn.ToString('s') }
} catch {}
try { $av = @(Get-CimInstance -Namespace root/SecurityCenter2 -ClassName AntiVirusProduct -ErrorAction Stop | ForEach-Object { [pscustomobject]@{ name = "$($_.displayName)"; state = [int]$_.productState } }) } catch {}
try { $startup = @(Get-CimInstance Win32_StartupCommand -ErrorAction Stop).Count } catch {}
# Task 44: how old the PC is and what can be upgraded (BIOS date, laptop or not, memory type and slots).
try { $b = Get-CimInstance Win32_BIOS -ErrorAction Stop | Select-Object -First 1; if ($b.ReleaseDate) { $biosDate = $b.ReleaseDate.ToString('s') } } catch {}
try { $ct = @((Get-CimInstance Win32_SystemEnclosure -ErrorAction Stop | Select-Object -First 1).ChassisTypes); if ($ct.Count) { $chassis = [int]$ct[0] } } catch {}
try {
  $mods = @(Get-CimInstance Win32_PhysicalMemory -ErrorAction Stop)
  if ($mods.Count) { $ramModules = $mods.Count; $ramType = [int]$mods[0].SMBIOSMemoryType }
  $arr = @(Get-CimInstance Win32_PhysicalMemoryArray -ErrorAction Stop | Where-Object { $_.Use -eq 3 })
  if ($arr.Count) { $ramSlots = [int]($arr | Measure-Object MemoryDevices -Sum).Sum }
} catch {}
}
$lastBoot = $null
if ($os) { $lastBoot = $os.LastBootUpTime.ToString('s') }   # not inline: `x = if ...` in a hashtable breaks PS 5.1
$ip = (Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.InterfaceAlias -notlike '*Loopback*' -and $_.IPAddress -notlike '169.254*' } | Select-Object -First 1).IPAddress
[pscustomobject]@{
  hostname = $cs.Name; os = "$($os.Caption) $($os.Version)"; cpu = "$($cpu.Name)".Trim(); cpu_cores = [int]$cpu.NumberOfCores
  ram_total_gb = [math]::Round($os.TotalVisibleMemorySize / 1MB, 1)
  ram_used_gb = [math]::Round(($os.TotalVisibleMemorySize - $os.FreePhysicalMemory) / 1MB, 1)
  disks = $disks; ip = "$ip"; last_boot = $lastBoot
  os_build = [int]$os.BuildNumber; cpu_threads = $threads; cpu_load = [int]$cpu.LoadPercentage
  sys_disk = $sysDisk; last_update = $lastUpdate; antivirus = $av; startup_count = $startup
  bios_date = $biosDate; chassis = $chassis; ram_type = $ramType; ram_modules = $ramModules; ram_slots = $ramSlots
} | ConvertTo-Json -Depth 3 -Compress
''';

String _str(Object? v, int max) {
  final s = (v ?? '').toString().trim();
  return s.length > max ? s.substring(0, max) : s;
}

double _num(Object? v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;

/// Bridge-shaped report from the PowerShell JSON, or null if it is not usable.
Map<String, dynamic>? parseSysinfoReport(String raw) {
  Object? data;
  try {
    data = jsonDecode(raw);
  } catch (_) {
    return null;
  }
  if (data is! Map) return null;
  final rawDisks = data['disks'];
  final disks = (rawDisks is List ? rawDisks : rawDisks is Map ? [rawDisks] : const [])
      .whereType<Map>()
      .take(26)
      .map((d) => {'name': _str(d['name'], 8), 'total_gb': _num(d['total_gb']), 'free_gb': _num(d['free_gb'])})
      .toList();
  final cores = data['cpu_cores'];
  return {
    'hostname': _str(data['hostname'], 255),
    'os': _str(data['os'], 255),
    'cpu': _str(data['cpu'], 255),
    'cpu_cores': cores is num ? cores.toInt() : null,
    'ram_total_gb': _num(data['ram_total_gb']),
    'ram_used_gb': _num(data['ram_used_gb']),
    'disks': disks,
    'ip': _str(data['ip'], 64),
    if (data['last_boot'] != null) 'last_boot': _str(data['last_boot'], 40),
  };
}

class SysInfo {
  final String computerName;
  final String os;
  final String cpu;
  final String ram; // "8,0 ГБ из 16,0 ГБ"
  final String ip;
  final String disk; // "82 ГБ из 256 ГБ (32% свободно)"
  final double? diskFreePercent; // 0.0–1.0, null when unknown
  final String lastBoot;
  final String peerId;
  final List<HealthItem> health;
  final PcAssessment assessment;
  SysInfo({
    required this.computerName, required this.os, required this.cpu,
    required this.ram, required this.ip, required this.disk,
    required this.diskFreePercent, required this.lastBoot,
    required this.peerId, required this.health, required this.assessment,
  });
}

enum HealthSeverity { ok, info, warn, err }

class HealthItem {
  final HealthSeverity severity;
  final String title;
  final String? subtitle;
  /// Stable id for the bridge/panel filters (disk_hdd, os_eol, ...); the texts may change.
  final String code;
  HealthItem({required this.severity, required this.title, this.subtitle, this.code = ''});

  Map<String, dynamic> toJson() => {'code': code, 'severity': severity.name, 'title': title, 'subtitle': subtitle};
}

class SysinfoCollector {
  /// [extras]: the page's slower probes (Get-HotFix can take long on a damaged WMI); the bridge
  /// report every few hours goes without them, so they can never cost it its data.
  Future<String?> _runReport({bool extras = false}) async {
    try {
      final result = await Process.run(
        'powershell', ['-NoProfile', '-NonInteractive', '-Command', _reportScript.replaceFirst('__EXTRAS__', extras ? 'yes' : 'no')],
        stdoutEncoding: utf8,
      ).timeout(const Duration(seconds: 60));
      return result.stdout.toString().trim();
    } catch (_) {
      return null;
    }
  }

  /// The PC assessment in the bridge's /health shape (with the page's extra probes); null when
  /// PowerShell gave nothing usable.
  Future<Map<String, dynamic>?> collectHealth() async {
    final raw = decodeReport(await _runReport(extras: true));
    if (raw == null) return null;
    final now = DateTime.now();
    final a = assessPc(raw, now);
    return a.items.isEmpty ? null : a.toBridgeJson(now);
  }

  /// Structured snapshot sent to the bridge; null when PowerShell is unavailable.
  Future<Map<String, dynamic>?> collectReport() async {
    final raw = await _runReport();
    return raw == null ? null : parseSysinfoReport(raw);
  }

  /// "My computer" page: the same UTF-8 JSON report as the bridge gets. Text is formatted here, not by
  /// PowerShell: its console output is in the OEM code page and its numbers/dates follow the Windows
  /// locale ("0,14", "5 декабря 2026 г."), which garbled the page and broke the disk/reboot checks.
  Future<SysInfo> collect(String peerId) async {
    final raw = await _runReport(extras: true);
    return sysInfoFromReport(raw == null ? null : parseSysinfoReport(raw), peerId, DateTime.now(),
        raw: decodeReport(raw));
  }
}

/// The report script's JSON object as is (with the fields the bridge does not take), or null.
Map<String, dynamic>? decodeReport(String? raw) {
  if (raw == null) return null;
  try {
    final d = jsonDecode(raw);
    return d is Map ? Map<String, dynamic>.from(d) : null;
  } catch (_) {
    return null;
  }
}

String _gb(double v, {int digits = 1}) => v.toStringAsFixed(digits).replaceAll('.', ',');

/// Page model from a [parseSysinfoReport] map (null when PowerShell failed: dashes, no checks).
/// [raw] (decodeReport) adds the probes the bridge does not store; without it the checks use [r] only.
SysInfo sysInfoFromReport(Map<String, dynamic>? r, String peerId, DateTime now, {Map<String, dynamic>? raw}) {
  String text(String key) {
    final v = (r?[key] ?? '').toString().trim();
    return v.isEmpty ? '—' : v;
  }

  final ramTotal = r == null ? 0.0 : _num(r['ram_total_gb']);
  final ramUsed = r == null ? 0.0 : _num(r['ram_used_gb']);
  final ram = ramTotal > 0 ? '${_gb(ramUsed)} ГБ из ${_gb(ramTotal)} ГБ' : '—';

  final disks = (r?['disks'] as List?)?.whereType<Map>().toList() ?? const <Map>[];
  final c = disks.firstWhere((d) => '${d['name']}'.toUpperCase() == 'C', orElse: () => const {});
  final total = _num(c['total_gb']);
  final free = _num(c['free_gb']);
  final double? freeShare = total > 0 ? (free / total).clamp(0.0, 1.0).toDouble() : null;
  final disk = freeShare == null
      ? '—'
      : '${_gb(free, digits: 0)} ГБ из ${_gb(total, digits: 0)} ГБ (${(freeShare * 100).round()}% свободно)';

  final boot = r?['last_boot'] == null ? null : DateTime.tryParse('${r!['last_boot']}');
  String two(int n) => n.toString().padLeft(2, '0');
  final lastBoot = boot == null
      ? '—'
      : '${two(boot.day)}.${two(boot.month)}.${boot.year} ${two(boot.hour)}:${two(boot.minute)}';

  final assessment = assessPc(raw ?? r, now);
  return SysInfo(
    computerName: text('hostname'),
    os: text('os'),
    cpu: text('cpu'),
    ram: ram,
    ip: text('ip'),
    disk: disk,
    diskFreePercent: freeShare,
    lastBoot: lastBoot,
    peerId: peerId,
    assessment: assessment,
    health: assessment.items,
  );
}

/// Checks for the page; a value that could not be read gives no check rather than a false "ok".
List<HealthItem> computeHealth(double? diskFreeShare, DateTime? lastBoot, DateTime now) {
  final items = <HealthItem>[];

  if (diskFreeShare != null) {
    if (diskFreeShare < 0.15) {
      items.add(HealthItem(code: 'disk_full', severity: HealthSeverity.err, title: 'Диск C: почти заполнен', subtitle: 'Свободно менее 15%'));
    } else if (diskFreeShare < 0.25) {
      items.add(HealthItem(code: 'disk_low', severity: HealthSeverity.warn, title: 'Диск C: заканчивается место', subtitle: 'Свободно менее 25%'));
    } else {
      items.add(HealthItem(code: 'disk_ok', severity: HealthSeverity.ok, title: 'Место на диске в норме'));
    }
  }

  if (lastBoot != null) {
    final days = now.difference(lastBoot).inDays;
    if (days > 7) {
      items.add(HealthItem(code: 'reboot_old', severity: HealthSeverity.warn, title: 'Давно не перезагружался', subtitle: 'Последняя перезагрузка $days дн. назад'));
    } else {
      items.add(HealthItem(code: 'reboot_ok', severity: HealthSeverity.ok, title: 'Компьютер перезагружался недавно'));
    }
  }

  return items;
}
