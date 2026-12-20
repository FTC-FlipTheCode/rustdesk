import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:shared_preferences/shared_preferences.dart';

// [agent] Task 36: banners on the home screen. The bridge sends them in `GET /api/device/{id}/config`;
// «outage» (mass failure) is prominent and stays, «promo» is a calm card the client may close —
// a closed one comes back only when the admin edits it (new `updated_at`).

class AgentBanner {
  final int id;
  final String kind; // "outage" | "promo"
  final String title;
  final String text;
  final String? link;
  final String? imageUrl;
  final bool closable;
  final String updatedAt;

  const AgentBanner({required this.id, required this.kind, this.title = '', this.text = '', this.link,
      this.imageUrl, this.closable = false, this.updatedAt = ''});

  /// Null for an entry the agent cannot show (no id, unknown kind, nothing to say).
  static AgentBanner? tryParse(Object? o) {
    if (o is! Map) return null;
    final id = o['id'];
    final kind = o['kind'];
    if (id is! num || (kind != 'outage' && kind != 'promo')) return null;
    String? str(Object? v) => v is String && v.trim().isNotEmpty ? v.trim() : null;
    final b = AgentBanner(
      id: id.toInt(),
      kind: kind as String,
      title: str(o['title']) ?? '',
      text: str(o['text']) ?? '',
      link: str(o['link']),
      imageUrl: str(o['image_url']),
      closable: o['closable'] == true,
      updatedAt: str(o['updated_at']) ?? '',
    );
    return b.title.isEmpty && b.text.isEmpty && b.imageUrl == null ? null : b;
  }

  static List<AgentBanner> listFromJson(Object? o) =>
      o is List ? o.map(tryParse).whereType<AgentBanner>().toList() : const [];

  Map<String, dynamic> toJson() => {
        'id': id, 'kind': kind, 'title': title, 'text': text, 'link': link, 'image_url': imageUrl,
        'closable': closable, 'updated_at': updatedAt,
      };

  bool get isOutage => kind == 'outage';

  /// An outage notice never closes, whatever the flag says.
  bool get canClose => !isOutage && closable;

  /// Identifies this edition of the banner: closing remembers it, a new edition shows again.
  String get key => '$id@$updatedAt';

  /// The link opens only when it is https on yapomogu.com or its subdomain (checked here too).
  String? get safeLink => isAllowedBannerLink(link) ? link : null;
}

bool isAllowedBannerLink(String? link) {
  if (link == null) return false;
  final u = Uri.tryParse(link.trim());
  if (u == null || u.scheme != 'https' || u.userInfo.isNotEmpty || (u.hasPort && u.port != 443)) return false;
  final host = u.host.toLowerCase();
  return host == 'yapomogu.com' || host.endsWith('.yapomogu.com');
}

/// What the home page shows: outage notices first, then promos the client has not closed.
List<AgentBanner> visibleBanners(List<AgentBanner> all, Set<String> closed) => [
      ...all.where((b) => b.isOutage),
      ...all.where((b) => !b.isOutage && !(b.canClose && closed.contains(b.key))),
    ];

String bannerDay(DateTime now) =>
    '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';

/// Closed banners, impressions already counted today and the last banner list, kept between launches.
class BannerStore {
  static const _closedKey = 'yp_banner_closed';
  static const _seenKey = 'yp_banner_seen';
  static const _listKey = 'yp_banners';

  Future<Set<String>> closed() async =>
      ((await SharedPreferences.getInstance()).getStringList(_closedKey) ?? const []).toSet();

  /// Remember [b] as closed; entries of banners no longer sent are dropped.
  Future<Set<String>> close(AgentBanner b, List<AgentBanner> current) async {
    final prefs = await SharedPreferences.getInstance();
    final keep = current.map((x) => x.key).toSet();
    final set = (prefs.getStringList(_closedKey) ?? const []).where(keep.contains).toSet()..add(b.key);
    await prefs.setStringList(_closedKey, set.toList());
    return set;
  }

  /// True once per banner per day: the caller then sends an impression.
  Future<bool> markImpression(int bannerId, DateTime now) async {
    final prefs = await SharedPreferences.getInstance();
    final day = bannerDay(now);
    final seen = (prefs.getStringList(_seenKey) ?? const []).where((e) => e.endsWith('@$day')).toSet();
    final entry = '$bannerId@$day';
    if (!seen.add(entry)) return false;
    await prefs.setStringList(_seenKey, seen.toList());
    return true;
  }

  Future<List<AgentBanner>> lastList() async {
    final raw = (await SharedPreferences.getInstance()).getString(_listKey);
    if (raw == null) return const [];
    try {
      return AgentBanner.listFromJson(jsonDecode(raw));
    } catch (_) {
      return const [];
    }
  }

  Future<void> saveList(List<AgentBanner> list) async =>
      (await SharedPreferences.getInstance()).setString(_listKey, jsonEncode(list.map((b) => b.toJson()).toList()));
}

/// Banner pictures on disk by id + updated_at, so a picture is downloaded once per edition.
class BannerImageCache {
  static const maxBytes = 1024 * 1024;
  final Directory dir;
  final Future<Uint8List> Function(String path) fetch;
  final Map<String, Future<Uint8List?>> _inFlight = {};

  BannerImageCache({required this.dir, required this.fetch});

  static Directory get defaultDir => Directory('${Directory.systemTemp.path}${Platform.pathSeparator}yapomogu-banners');

  /// File name for this edition: the id and a digest of updated_at (it may hold «:» and «+»).
  static String fileName(AgentBanner b) =>
      'banner-${b.id}-${b.updatedAt.codeUnits.fold<int>(17, (h, c) => (h * 31 + c) & 0x7fffffff)}.img';

  Future<Uint8List?> load(AgentBanner b) {
    if (b.imageUrl == null) return Future.value(null);
    return _inFlight.putIfAbsent(fileName(b), () => _load(b));
  }

  Future<Uint8List?> _load(AgentBanner b) async {
    final name = fileName(b);
    final file = File('${dir.path}${Platform.pathSeparator}$name');
    try {
      if (await file.exists()) return await file.readAsBytes();
    } catch (_) {}
    try {
      final bytes = await fetch(b.imageUrl!);
      if (bytes.isEmpty || bytes.length > maxBytes) return null;
      try {
        await dir.create(recursive: true);
        // Older editions of this banner are not needed any more.
        await for (final f in dir.list()) {
          final n = f.uri.pathSegments.last;
          if (n.startsWith('banner-${b.id}-') && n != name) await f.delete();
        }
        await file.writeAsBytes(bytes, flush: true);
      } catch (_) {}
      return bytes;
    } catch (_) {
      _inFlight.remove(name); // try again next time the banner is built
      return null;
    }
  }
}
