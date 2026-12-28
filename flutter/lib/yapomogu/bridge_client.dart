import 'dart:convert';
import 'dart:typed_data';
import 'package:http/http.dart' as http;

import 'agent_secret.dart';
import 'poll_config.dart';
import 'requester.dart';

/// A branch of the client's company the employee picks on the registration screen (task 42).
class BranchInfo {
  final int id;
  final String name;
  const BranchInfo({required this.id, required this.name});
  factory BranchInfo.fromJson(Map<String, dynamic> j) => BranchInfo(id: j['id'] as int, name: j['name'] as String? ?? '');
  Map<String, dynamic> toJson() => {'id': id, 'name': name};
}

class CompanyInfo {
  final int entityId;
  final String companyName;
  /// Task 42: active branches A→Z; empty from an older bridge or for a company without branches.
  final List<BranchInfo> branches;
  CompanyInfo({required this.entityId, required this.companyName, this.branches = const []});
  factory CompanyInfo.fromJson(Map<String, dynamic> j) => CompanyInfo(
        entityId: j['entity_id'] as int,
        companyName: j['company_name'] as String,
        branches: (j['branches'] as List<dynamic>? ?? const [])
            .map((b) => BranchInfo.fromJson(b as Map<String, dynamic>))
            .toList(),
      );
}

class ContactResult {
  /// "confirmed" (task 42: the PC is connected at once), "pending", "needs_clarification"
  final String status;
  final int? glpiContactId;
  final String? hint; // "add_phone" | "add_name"
  ContactResult({required this.status, this.glpiContactId, this.hint});
  factory ContactResult.fromJson(Map<String, dynamic> j) => ContactResult(
        status: j['status'] as String,
        glpiContactId: j['glpi_contact_id'] as int?,
        hint: j['hint'] as String?,
      );
}

/// Consent to personal data processing (task 33): `GET /api/consent`, and `consent` in the device status
/// with the version this PC accepted. An older bridge sends nothing — nothing is required then.
class ConsentInfo {
  final bool required;
  final int version;
  final String url;
  final int? acceptedVersion;
  const ConsentInfo({required this.required, required this.version, this.url = '', this.acceptedVersion});

  static const none = ConsentInfo(required: false, version: 0);

  factory ConsentInfo.fromJson(Map<String, dynamic> j) => ConsentInfo(
        required: j['required'] == true,
        version: (j['version'] as num?)?.toInt() ?? 0,
        url: j['url'] as String? ?? '',
        acceptedVersion: (j['accepted_version'] as num?)?.toInt(),
      );

  /// A registered PC must accept this text before it goes on (a new version asks again).
  bool get needsAcceptance => required && acceptedVersion != version;

  /// Anything to show: an older bridge has no consent text at all.
  bool get known => required || url.isNotEmpty;
}

class DeviceStatus {
  final String status; // "pending", "pending_new_company", "confirmed", "rejected"
  final int? glpiContactId;
  // Sent for a confirmed device: who it belongs to (the agent's greeting and sidebar).
  final String contactName;
  final String companyName;
  final String branchName;
  final ConsentInfo consent;
  /// Task 42: confirmed without anyone telling their name (GPO install) — the agent asks once, optionally.
  final bool contactMissing;
  DeviceStatus({required this.status, this.glpiContactId, this.contactName = '', this.companyName = '',
      this.branchName = '', this.consent = ConsentInfo.none, this.contactMissing = false});
  factory DeviceStatus.fromJson(Map<String, dynamic> j) => DeviceStatus(
        status: j['status'] as String,
        glpiContactId: j['glpi_contact_id'] as int?,
        contactName: j['contact_name'] as String? ?? '',
        companyName: j['company_name'] as String? ?? '',
        branchName: j['branch_name'] as String? ?? '',
        consent: j['consent'] is Map<String, dynamic>
            ? ConsentInfo.fromJson(j['consent'] as Map<String, dynamic>)
            : ConsentInfo.none,
        contactMissing: j['contact_missing'] == true,
      );
}

/// One row of the chat as the bridge keeps it (task 43). An older bridge sends only id, content, created_at:
/// sender then defaults to the technician (it only ever served their replies).
class AgentMessage {
  final int id;
  final String content;
  final String createdAt;
  final String sender; // client | technician | assistant | system
  final String kind; // text | screenshot
  final int? ticketId;
  final List<String> options; // quick replies of an assistant question
  AgentMessage({required this.id, required this.content, required this.createdAt, this.sender = 'technician',
      this.kind = 'text', this.ticketId, this.options = const []});
  factory AgentMessage.fromJson(Map<String, dynamic> j) => AgentMessage(
        id: j['id'] as int,
        content: j['content'] as String? ?? '',
        createdAt: j['created_at'] as String? ?? '',
        sender: j['sender'] as String? ?? 'technician',
        kind: j['kind'] as String? ?? 'text',
        ticketId: j['ticket_id'] as int?,
        options: ((j['options'] as List<dynamic>?) ?? const []).map((e) => e.toString()).toList(),
      );

  /// The bridge's UTC time in the PC's own clock; null when missing or unreadable.
  DateTime? get localTime {
    if (createdAt.isEmpty) return null;
    final utc = DateTime.tryParse(createdAt.endsWith('Z') || createdAt.contains('+') ? createdAt : '${createdAt}Z');
    return utc?.toLocal();
  }
}

/// The agent's one chat (task 43): the current question's ticket (null — none yet or only a draft),
/// its last messages, and whether older ones exist.
class ChatState {
  final AgentTicket? ticket;
  final bool draft;
  final List<AgentMessage> messages;
  final bool more;
  const ChatState({this.ticket, this.draft = false, this.messages = const [], this.more = false});
  factory ChatState.fromJson(Map<String, dynamic> j) => ChatState(
        ticket: j['ticket'] == null ? null : AgentTicket.fromJson(j['ticket'] as Map<String, dynamic>),
        draft: j['draft'] as bool? ?? false,
        messages: ((j['messages'] as List<dynamic>?) ?? const [])
            .map((e) => AgentMessage.fromJson(e as Map<String, dynamic>))
            .toList(),
        more: j['more'] as bool? ?? false,
      );
}

/// A page of one ticket's messages in «История», oldest first.
class HistoryPage {
  final List<AgentMessage> messages;
  final bool more;
  const HistoryPage(this.messages, this.more);
}

/// GLPI ticket of this computer as the bridge shows it (status: 1 new … 5 solved, 6 closed).
class AgentTicket {
  final int id;
  final String title;
  final int status;
  final String statusLabel;
  final String date;
  final String technician;
  final int? rating;
  final bool isOpen;
  const AgentTicket({required this.id, required this.title, required this.status, required this.statusLabel,
      this.date = '', this.technician = '', this.rating, this.isOpen = true});

  factory AgentTicket.fromJson(Map<String, dynamic> j) => AgentTicket(
        id: j['id'] as int,
        title: j['title'] as String? ?? '',
        status: j['status'] as int? ?? 0,
        statusLabel: j['status_label'] as String? ?? '',
        date: j['date'] as String? ?? '',
        technician: j['technician'] as String? ?? '',
        rating: j['rating'] as int?,
        isOpen: j['is_open'] as bool? ?? true,
      );

  /// The technician marked it solved; the client confirms or reopens it.
  bool get awaitsConfirmation => status == 5;

  AgentTicket copyWith({int? status, String? statusLabel, int? rating, bool? isOpen}) => AgentTicket(
      id: id, title: title, status: status ?? this.status, statusLabel: statusLabel ?? this.statusLabel,
      date: date, technician: technician, rating: rating ?? this.rating, isOpen: isOpen ?? this.isOpen);
}

/// The open ticket the next chat message joins (variant A); none — the message starts a new ticket.
class CurrentTicket {
  final int id;
  final String title;
  const CurrentTicket({required this.id, this.title = ''});
  factory CurrentTicket.fromJson(Map<String, dynamic> j) =>
      CurrentTicket(id: j['id'] as int, title: j['title'] as String? ?? '');
}

/// A newer agent build the bridge wants this computer to install.
class AgentUpdate {
  final int build;
  final String sha256;
  final String url;
  const AgentUpdate({required this.build, required this.sha256, required this.url});
  factory AgentUpdate.fromJson(Map<String, dynamic> j) =>
      AgentUpdate(build: j['build'] as int, sha256: j['sha256'] as String, url: j['url'] as String);
}

/// Unattended-access state for this computer; the password is present only while the switch is on.
class AccessState {
  final bool unattended;
  final String? password;
  const AccessState({required this.unattended, this.password});
  factory AccessState.fromJson(Map<String, dynamic> j) =>
      AccessState(unattended: j['unattended'] as bool? ?? false, password: j['password'] as String?);
}

class BridgeException implements Exception {
  final int statusCode;
  final String detail;
  BridgeException(this.statusCode, this.detail);
  @override
  String toString() => 'BridgeException($statusCode): $detail';
}

/// The bridge does not accept the stored agent secret (an admin reset it): enrol again (task 17).
class AgentSecretRejected implements Exception {}

class BridgeClient {
  final String baseUrl;
  final http.Client _http;

  /// X-Agent-Secret for every request keyed by the peer id (task 17); empty before enrolment.
  final Future<Map<String, String>> Function() _secretHeaders;

  BridgeClient({required this.baseUrl, http.Client? httpClient, Future<Map<String, String>> Function()? secretHeaders})
      : _http = httpClient ?? http.Client(),
        _secretHeaders = secretHeaders ?? AgentSecret.headers;

  Future<Map<String, String>> _h([String contentType = 'application/json']) async =>
      {'Content-Type': contentType, ...await _secretHeaders()};

  Future<Map<String, dynamic>> _post(String path, Map<String, dynamic> body) async {
    final resp = await _http.post(
      Uri.parse('$baseUrl$path'),
      headers: await _h(),
      body: jsonEncode(body),
    );
    if (resp.statusCode >= 400) {
      String detail;
      try {
        final errData = jsonDecode(resp.body) as Map<String, dynamic>;
        detail = errData['detail']?.toString() ?? resp.body;
      } catch (_) {
        detail = resp.body;
      }
      throw BridgeException(resp.statusCode, detail);
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    return data;
  }

  static String _detail(http.Response resp) {
    try {
      final d = jsonDecode(utf8.decode(resp.bodyBytes));
      if (d is Map && d['detail'] != null) return d['detail'].toString();
    } catch (_) {}
    return resp.body;
  }

  /// A POST the bridge answers with 204 and no body.
  Future<void> _postNoContent(String path, Map<String, dynamic> body) async {
    final resp = await _http.post(Uri.parse('$baseUrl$path'), headers: await _h(), body: jsonEncode(body));
    if (resp.statusCode >= 400) throw BridgeException(resp.statusCode, _detail(resp));
  }

  Future<Map<String, dynamic>> _get(String path) async {
    final resp = await _http.get(Uri.parse('$baseUrl$path'), headers: await _h());
    if (resp.statusCode >= 400) throw BridgeException(resp.statusCode, _detail(resp));
    return jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
  }

  Future<CompanyInfo> identifyCompany(String inn, String peerId) async {
    final data = await _post('/api/identify/company', {'inn': inn, 'peer_id': peerId});
    return CompanyInfo.fromJson(data);
  }

  Future<ContactResult> identifyContact({
    required String peerId,
    required int entityId,
    String? phone,
    String? name,
    int? consentVersion,
    int? branchId,
    String? branchText,
  }) async {
    final data = await _post('/api/identify/contact', {
      'peer_id': peerId,
      'entity_id': entityId,
      if (phone != null) 'phone': phone,
      if (name != null) 'name': name,
      if (consentVersion != null) 'consent_version': consentVersion,
      if (branchId != null) 'branch_id': branchId,
      if (branchText != null && branchText.isNotEmpty) 'branch_text': branchText,
    });
    return ContactResult.fromJson(data);
  }

  /// Task 42: who sits at a PC that was connected without a name (GPO); true — matched a GLPI contact.
  Future<bool> saveContact(String peerId, {String? name, String? phone}) async {
    final data = await _post('/api/device/$peerId/contact', {
      if (name != null && name.isNotEmpty) 'name': name,
      if (phone != null && phone.isNotEmpty) 'phone': phone,
    });
    return data['matched'] == true;
  }

  /// Task 34: the INN is not in GLPI — leave a connection request; the answer is `pending_new_company`.
  Future<String> requestNewCompany({
    required String peerId,
    required String inn,
    required String name,
    required String phone,
    int? consentVersion,
  }) async {
    final data = await _post('/api/identify/new-company', {
      'peer_id': peerId,
      'inn': inn,
      'name': name,
      'phone': phone,
      if (consentVersion != null) 'consent_version': consentVersion,
    });
    return data['status'] as String? ?? 'pending_new_company';
  }

  /// The current consent text (task 33); [ConsentInfo.none] from an older bridge that does not know it.
  Future<ConsentInfo> fetchConsent() async {
    final resp = await _http.get(Uri.parse('$baseUrl/api/consent'), headers: await _h());
    if (resp.statusCode == 404) return ConsentInfo.none;
    if (resp.statusCode != 200) throw BridgeException(resp.statusCode, _detail(resp));
    return ConsentInfo.fromJson(jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>);
  }

  /// A registered PC accepts consent text [version]; 409 `consent_version_stale` — the text changed meanwhile.
  Future<void> acceptConsent(String peerId, int version) =>
      _postNoContent('/api/device/$peerId/consent', {'version': version});

  /// Banner statistics (task 36): `impression` or `click`; 204.
  Future<void> bannerEvent(String peerId, int bannerId, String event) =>
      _postNoContent('/api/device/$peerId/banner-event', {'banner_id': bannerId, 'event': event});

  /// A banner picture: [path] is relative to the bridge (`/api/...`), fetched with the agent secret.
  Future<Uint8List> bannerImage(String path) async {
    if (!path.startsWith('/') || path.startsWith('//')) throw BridgeException(0, 'not a bridge path');
    final resp = await _http.get(Uri.parse('$baseUrl$path'), headers: await _secretHeaders());
    if (resp.statusCode != 200) throw BridgeException(resp.statusCode, 'image');
    return resp.bodyBytes;
  }

  Future<DeviceStatus> deviceStatus(String peerId) async {
    final data = await _get('/api/device/status/$peerId');
    return DeviceStatus.fromJson(data);
  }

  Future<void> sendMessage(String peerId, String content) async {
    await _post('/api/device/$peerId/message', {'content': content});
  }

  Future<List<AgentMessage>> getMessages(String peerId, {int since = 0}) async {
    final resp = await _http.get(
      Uri.parse('$baseUrl/api/device/$peerId/messages?since=$since'),
      headers: await _h(),
    );
    if (resp.statusCode >= 400) throw BridgeException(resp.statusCode, resp.body);
    final list = jsonDecode(utf8.decode(resp.bodyBytes)) as List<dynamic>;
    return list.map((e) => AgentMessage.fromJson(e as Map<String, dynamic>)).toList();
  }

  /// PC assessment ("Состояние компьютера"); 204 like sysinfo. An older bridge answers 404.
  Future<void> reportHealth(String peerId, Map<String, dynamic> health) async {
    final resp = await _http.post(
      Uri.parse('$baseUrl/api/device/$peerId/health'),
      headers: await _h(),
      body: jsonEncode(health),
    );
    if (resp.statusCode >= 400) throw BridgeException(resp.statusCode, resp.body);
  }

  /// Task 44: «Подобрать новый компьютер» / «Ускорить этот компьютер». "created", or "exists" while the
  /// earlier request is still open. BridgeException 403 upgrade_offers_off, 409 not_confirmed, 503 glpi_unavailable.
  Future<String> requestUpgrade(String peerId) async =>
      (await _post('/api/device/$peerId/upgrade-request', {}))['status']?.toString() ?? 'created';

  /// When this PC last asked for an upgrade, or null (also on an older bridge).
  Future<DateTime?> upgradeRequestSentAt(String peerId) async {
    final resp = await _http.get(Uri.parse('$baseUrl/api/device/$peerId/upgrade-request'), headers: await _h());
    if (resp.statusCode != 200) return null;
    final sent = (jsonDecode(resp.body) as Map<String, dynamic>)['sent_at'];
    return sent is String ? DateTime.tryParse(sent)?.toLocal() : null;
  }

  /// Hardware snapshot; the bridge answers 204 with an empty body.
  Future<void> reportSysinfo(String peerId, Map<String, dynamic> report) async {
    final resp = await _http.post(
      Uri.parse('$baseUrl/api/device/$peerId/sysinfo'),
      headers: await _h(),
      body: jsonEncode(report),
    );
    if (resp.statusCode >= 400) {
      String detail = resp.body;
      try {
        detail = (jsonDecode(resp.body) as Map<String, dynamic>)['detail']?.toString() ?? resp.body;
      } catch (_) {}
      throw BridgeException(resp.statusCode, detail);
    }
  }

  /// [refresh] — read GLPI now instead of the bridge's copy (up to 5 minutes old).
  Future<List<AgentTicket>> getTickets(String peerId, {bool refresh = false}) async {
    final resp = await _http.get(Uri.parse('$baseUrl/api/device/$peerId/tickets${refresh ? '?refresh=1' : ''}'),
        headers: await _h());
    if (resp.statusCode >= 400) throw BridgeException(resp.statusCode, resp.body);
    final list = jsonDecode(utf8.decode(resp.bodyBytes)) as List<dynamic>;
    return list.map((e) => AgentTicket.fromJson(e as Map<String, dynamic>)).toList();
  }

  /// Where the next chat message goes: the open ticket, or null.
  Future<CurrentTicket?> currentTicket(String peerId) async {
    final resp = await _http.get(Uri.parse('$baseUrl/api/device/$peerId/current-ticket'), headers: await _h());
    if (resp.statusCode >= 400) throw BridgeException(resp.statusCode, resp.body);
    final t = (jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>)['ticket'];
    return t == null ? null : CurrentTicket.fromJson(t as Map<String, dynamic>);
  }

  /// The chat on start (task 43). An older bridge answers 404: the caller keeps the in-memory chat.
  Future<ChatState> getChat(String peerId) async {
    final resp = await _http.get(Uri.parse('$baseUrl/api/device/$peerId/chat'), headers: await _h());
    if (resp.statusCode >= 400) throw BridgeException(resp.statusCode, resp.body);
    return ChatState.fromJson(jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>);
  }

  /// «История»: messages of one ticket; [before] — the oldest id already shown, for the page before it.
  Future<HistoryPage> getTicketMessages(String peerId, int ticketId, {int? before, int limit = 50}) async {
    final query = {'limit': '$limit', if (before != null) 'before': '$before'};
    final uri = Uri.parse('$baseUrl/api/device/$peerId/tickets/$ticketId/messages').replace(queryParameters: query);
    final resp = await _http.get(uri, headers: await _h());
    if (resp.statusCode >= 400) throw BridgeException(resp.statusCode, resp.body);
    final data = jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
    return HistoryPage(
      ((data['messages'] as List<dynamic>?) ?? const [])
          .map((e) => AgentMessage.fromJson(e as Map<String, dynamic>))
          .toList(),
      data['more'] as bool? ?? false,
    );
  }

  /// «Продолжить в чате»: an open ticket from «История» becomes the chat.
  Future<ChatState> continueTicket(String peerId, int ticketId) async {
    final resp = await _http.post(Uri.parse('$baseUrl/api/device/$peerId/tickets/$ticketId/continue'),
        headers: await _h(), body: '{}');
    if (resp.statusCode >= 400) throw BridgeException(resp.statusCode, _detail(resp));
    return ChatState.fromJson(jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>);
  }

  /// «Новая заявка»: the next messages make a new ticket instead of joining the open one.
  Future<void> startNewTicket(String peerId) async {
    await _post('/api/device/$peerId/ticket/new', {});
  }

  Future<void> answerSolution(String peerId, int ticketId, {required bool accepted, String comment = ''}) async {
    await _post('/api/device/$peerId/tickets/$ticketId/solution', {'accepted': accepted, 'comment': comment});
  }

  Future<void> rateTicket(String peerId, int ticketId, int value, {String comment = ''}) async {
    await _post('/api/device/$peerId/tickets/$ticketId/rating', {'value': value, 'comment': comment});
  }

  Future<void> sendScreenshot(String peerId, Uint8List png) async {
    final resp = await _http.post(Uri.parse('$baseUrl/api/device/$peerId/screenshot'),
        headers: await _h('image/png'), body: png);
    if (resp.statusCode >= 400) throw BridgeException(resp.statusCode, resp.body);
  }

  /// Any attached file, raw body; the bridge zips unusual types itself (≤ 25 МБ).
  Future<void> sendFile(String peerId, String name, Uint8List data) async {
    final uri = Uri.parse('$baseUrl/api/device/$peerId/file').replace(queryParameters: {'name': name});
    final resp = await _http.post(uri, headers: await _h('application/octet-stream'), body: data)
        .timeout(const Duration(minutes: 5));
    if (resp.statusCode >= 400) throw BridgeException(resp.statusCode, resp.body);
  }

  /// Staff name for a technician's RustDesk ID, or null when the panel does not know it.
  /// Whether [rustdeskId] is in the panel's «Сотрудники» (task 41): staff with a name, unknown (404), or
  /// unverified when the bridge could not say.
  Future<Requester> lookupStaff(String peerId, String rustdeskId,
      {Duration timeout = const Duration(seconds: 5)}) async {
    try {
      // A slow network must not keep the request window «checking» for its whole minute.
      final resp = await _http
          .get(Uri.parse('$baseUrl/api/device/$peerId/technician/$rustdeskId'), headers: await _h())
          .timeout(timeout);
      if (resp.statusCode == 404 && _detail(resp) == 'unknown_technician') return Requester.unknown;
      if (resp.statusCode != 200) return Requester.unverified;
      final name = (jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>)['name'] as String? ?? '';
      return Requester(RequesterKind.staff, name);
    } catch (_) {
      return Requester.unverified;
    }
  }

  Future<void> sessionEnded(String peerId) async {
    await _post('/api/device/$peerId/session-ended', {});
  }

  /// The build to install, or null when this one is current (HTTP 204).
  Future<AgentUpdate?> checkUpdate(String peerId, int build) async {
    final resp = await _http.get(Uri.parse('$baseUrl/api/device/$peerId/update?build=$build'), headers: await _h());
    if (resp.statusCode == 204) return null;
    if (resp.statusCode >= 400) throw BridgeException(resp.statusCode, resp.body);
    return AgentUpdate.fromJson(jsonDecode(resp.body) as Map<String, dynamic>);
  }

  /// How often to report (task 25); defaults when the bridge does not answer.
  Future<PollConfig> fetchConfig(String peerId) async {
    final resp = await _http.get(Uri.parse('$baseUrl/api/device/$peerId/config'), headers: await _h());
    if (resp.statusCode != 200) throw BridgeException(resp.statusCode, resp.body);
    return PollConfig.fromJson(jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>);
  }

  /// The result of the last self-update (task 27): the panel shows a failed one with its log.
  Future<void> reportUpdate(String peerId, {required int build, required bool ok, String error = '', String log = ''}) async {
    await _post('/api/device/$peerId/update-report', {'build': build, 'ok': ok, 'error': error, 'log': log});
  }

  Future<List<int>> download(String path) async {
    final resp = await _http.get(Uri.parse('$baseUrl$path'));
    if (resp.statusCode != 200) throw BridgeException(resp.statusCode, 'download failed');
    return resp.bodyBytes;
  }

  /// The agent's one-time secret, or null when it already has one (409) or the device is not confirmed yet.
  Future<String?> enroll(String peerId) async {
    final resp = await _http.post(Uri.parse('$baseUrl/api/device/$peerId/enroll'), headers: const {'Content-Type': 'application/json'});
    if (resp.statusCode == 409 || resp.statusCode == 404) return null;
    if (resp.statusCode >= 400) throw BridgeException(resp.statusCode, resp.body);
    return (jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>)['agent_secret'] as String?;
  }

  /// Unattended-access state, or null when the bridge does not accept this secret.
  Future<AccessState?> fetchAccess(String peerId, String agentSecret) async {
    final resp = await _http.get(Uri.parse('$baseUrl/api/device/$peerId/access'),
        headers: {'Content-Type': 'application/json', 'X-Agent-Secret': agentSecret});
    if (resp.statusCode == 403) throw AgentSecretRejected();
    if (resp.statusCode == 401 || resp.statusCode == 404) return null;
    if (resp.statusCode >= 400) throw BridgeException(resp.statusCode, resp.body);
    return AccessState.fromJson(jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>);
  }

  /// One-time token for this PC's RustDesk service to enrol for remote jobs (ADR 0016); null when the
  /// service is already enrolled (409) or the bridge does not accept this secret.
  Future<String?> serviceToken(String peerId, String agentSecret) async {
    final resp = await _http.post(Uri.parse('$baseUrl/api/device/$peerId/service/token'),
        headers: {'Content-Type': 'application/json', 'X-Agent-Secret': agentSecret});
    if ([401, 403, 404, 409].contains(resp.statusCode)) return null;
    if (resp.statusCode >= 400) throw BridgeException(resp.statusCode, resp.body);
    return (jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>)['token'] as String?;
  }

  Future<void> ackMessage(String peerId, int messageId) async {
    await _post('/api/device/$peerId/ack', {'message_id': messageId});
  }

  void dispose() => _http.close();
}
