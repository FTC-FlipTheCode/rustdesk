import 'dart:async';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'agent_secret.dart';
import 'banners.dart';
import 'bridge_client.dart';
import 'build_info.dart';
import 'sse_client.dart';
import 'poll_config.dart';

/// text — a chat bubble; note — a centred status line; solve / rate — action cards for a ticket.
enum ChatKind { text, note, solve, rate }

/// Colour of a status note: info (blue), good (green), muted (grey).
enum NoteTone { info, good, muted }

/// Delivery of the client's own message (task 41): it is never lost silently.
enum SendState { sending, sent, failed }

/// What made the agent ask for the client's attention while the chat is not on screen (task 41).
enum AttentionKind { message, solved }

class ChatAttention {
  final AttentionKind kind;
  final String text;
  const ChatAttention(this.kind, this.text);
}

/// «[Файл: Акт.pdf]» — how the bridge keeps an attached file in the chat history → «Акт.pdf».
String? fileFromHistory(String content) {
  final m = RegExp(r'^\[Файл: (.+)\]$').firstMatch(content.trim());
  return m?.group(1);
}

/// Attached files: up to the bridge's limit, checked here so a big file fails at once, not after uploading.
const kAgentFileMaxBytes = 25 * 1024 * 1024;

class ChatMessage {
  final int? id;
  final String content;
  final bool isOutgoing; // true = from the IT department to the client
  final String time;
  final ChatKind kind;
  final NoteTone tone;
  final AgentTicket? ticket;
  final Uint8List? image;
  /// A question of the intake assistant (task 43; later an AI): shown apart, with quick replies.
  final bool assistant;
  final List<String> options;
  /// A screenshot the client sent; from the bridge's history there is no picture, only this mark.
  final bool screenshot;
  /// «По вопросу «…»» — a technician reply about another (older) question than the chat's.
  final String context;
  final SendState sendState;
  ChatMessage({this.id, required this.content, required this.isOutgoing, required this.time,
      this.kind = ChatKind.text, this.tone = NoteTone.info, this.ticket, this.image,
      this.assistant = false, this.options = const [], this.screenshot = false, this.context = '',
      this.sendState = SendState.sent});

  ChatMessage withSendState(SendState s) => ChatMessage(id: id, content: content, isOutgoing: isOutgoing,
      time: time, kind: kind, tone: tone, ticket: ticket, image: image, assistant: assistant, options: options,
      screenshot: screenshot, context: context, sendState: s);

  /// A row of the bridge's history as a chat item; [time] already formatted for the screen.
  factory ChatMessage.fromBridge(AgentMessage m, {String time = '', String context = ''}) {
    switch (m.sender) {
      case 'system':
        return ChatMessage(id: m.id, content: m.content, isOutgoing: true, time: time, kind: ChatKind.note);
      case 'client':
        final shot = m.kind == 'screenshot';
        final file = m.kind == 'file' ? fileFromHistory(m.content) : null;
        return ChatMessage(id: m.id, content: shot ? 'Снимок экрана' : (file != null ? '📎 $file' : m.content),
            isOutgoing: false, time: time, screenshot: shot);
      case 'assistant':
        return ChatMessage(id: m.id, content: m.content, isOutgoing: true, time: time, assistant: true,
            options: m.options);
      default:
        return ChatMessage(id: m.id, content: m.content, isOutgoing: true, time: time, context: context);
    }
  }
}

String _hhmm(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

/// Time under a message: today — 10:14, another day — 18.12 10:14.
String chatTime(DateTime? t, {DateTime? now}) {
  if (t == null) return '';
  final today = now ?? DateTime.now();
  if (t.year == today.year && t.month == today.month && t.day == today.day) return _hhmm(t);
  return '${t.day.toString().padLeft(2, '0')}.${t.month.toString().padLeft(2, '0')} ${_hhmm(t)}';
}

/// What the chat strip says about the current question (no GLPI numbers: clients do not need them).
String questionStatus(AgentTicket t) {
  final who = t.technician.isEmpty ? '' : ' · ${t.technician}';
  switch (t.status) {
    case 1:
      return 'Ваш вопрос передан в IT-отдел';
    case 2:
    case 3:
      return 'Вопрос в работе$who';
    case 4:
      return 'Техник ждёт вашего ответа$who';
    case 5:
      return 'Техник отметил вопрос решённым — подтвердите';
    default:
      return '';
  }
}

// Shown to clients who cannot be identified (e.g. company INN not found).
const kYpHotlinePhone = '8 800 775-75-75';

/// newCompany — the INN is not in GLPI, the client leaves a connection request (task 34);
/// newCompanyPending — the request is sent, no chat or tickets until a technician links the PC.
enum SetupStep { inn, contact, needsClarification, waiting, confirmed, rejected, newCompany, newCompanyPending }

/// The name to greet the client by: "Иванов Иван" → "Иван", "Иванов Иван Петрович" → "Иван Петрович".
/// Empty when there is no name (or it is a phone number), so the greeting stays plain.
String greetingName(String fio) {
  final words = fio.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  if (words.isEmpty || words.any((w) => RegExp(r'\d').hasMatch(w))) return '';
  if (words.length == 1) return words.first;
  return words.sublist(1).join(' ');
}

class AgentController extends GetxController {
  final BridgeClient bridgeClient;
  final SseClient sseClient;
  final Future<String> Function() getPeerId;
  final Future<Map<String, dynamic>?> Function()? collectSysinfo;
  final Future<Map<String, dynamic>?> Function()? collectHealth;

  AgentController({
    required this.bridgeClient,
    required this.sseClient,
    required this.getPeerId,
    this.collectSysinfo,
    this.collectHealth,
    this.reconnectDelay = const Duration(seconds: 5),
    this.reconnectJitter = const Duration(seconds: 55),
    Random? random,
    BannerStore? bannerStore,
    BannerImageCache? bannerImages,
    DateTime Function()? clock,
    this.onAttention,
  })  : _random = random ?? Random(),
        _bannerStore = bannerStore ?? BannerStore(),
        _clock = clock ?? DateTime.now {
    _bannerImages = bannerImages ??
        BannerImageCache(dir: BannerImageCache.defaultDir, fetch: bridgeClient.bannerImage);
  }

  /// A technician reply or «Проблема решена?» arrived while the chat is not on screen: a Windows
  /// notification (attention.dart). Null in tests and in the connection-manager window.
  final void Function(ChatAttention)? onAttention;

  /// Re-read the access state now, not at the hourly check (the agent bindings run AccessSync): when the
  /// PC was just connected (or connected again after «Сбросить регистрацию») — the access key and the
  /// service token; and on «access_changed» — a technician switched unattended access or the password.
  void Function()? checkAccessNow;

  final BannerStore _bannerStore;
  late final BannerImageCache _bannerImages;
  final DateTime Function() _clock;

  /// Pause before reopening the event stream after it dropped: [reconnectDelay] plus a random
  /// share of [reconnectJitter]. When the bridge restarts every agent loses its stream at the same
  /// moment; the spread keeps ~4000 agents from reconnecting (and reloading tickets) in one second.
  final Duration reconnectDelay;
  final Duration reconnectJitter;
  final Random _random;

  Duration nextReconnectDelay() => reconnectDelay +
      Duration(milliseconds: (_random.nextDouble() * reconnectJitter.inMilliseconds).round());

  Timer? _sysinfoTimer;
  Timer? _healthTimer;
  /// Intervals and the fleet pause from the bridge (task 25); built-in values until it answers.
  PollConfig config = PollConfig.defaults;
  bool get paused => config.paused;

  final Rx<SetupStep> step = SetupStep.inn.obs;
  final RxString peerId = ''.obs;
  final RxString companyName = ''.obs;
  final RxInt entityId = 0.obs;
  final RxString contactName = ''.obs;
  final RxString branchName = ''.obs;
  final RxString error = ''.obs;
  final RxBool isLoading = false.obs;
  final RxList<ChatMessage> messages = <ChatMessage>[].obs;
  final RxString clarificationHint = ''.obs; // "add_phone" | "add_name"
  /// The INN of a company that is not in GLPI yet (task 34): the connection request carries it.
  final RxString newCompanyInn = ''.obs;
  /// Task 42: the company's branches from the INN step; the employee picks one or types theirs.
  final RxList<BranchInfo> branches = <BranchInfo>[].obs;
  /// Task 42: connected without a name (GPO install) — «Как к вам обращаться?» once, can be skipped.
  final RxBool contactMissing = false.obs;
  final RxBool contactPromptDismissed = false.obs;
  final RxBool contactSaving = false.obs;

  /// Consent text for registration (task 33); null until the bridge answered.
  final Rxn<ConsentInfo> consent = Rxn<ConsentInfo>();
  /// The consent version the client ticked on this PC; 0 — not ticked.
  final RxInt consentCheckedVersion = 0.obs;
  /// The bridge refused registration for want of consent: ask again on the current step.
  final RxBool consentAskAgain = false.obs;
  /// A registered PC must accept this (new) consent text before it goes on: a modal dialog.
  final Rxn<ConsentInfo> consentToAccept = Rxn<ConsentInfo>();
  final RxBool consentSaving = false.obs;
  final RxString consentError = ''.obs;
  DateTime? _lastIdentityRefresh;

  /// Home screen banners from the bridge (task 36) and the promos the client closed.
  final RxList<AgentBanner> banners = <AgentBanner>[].obs;
  final RxSet<String> closedBanners = <String>{}.obs;
  final RxList<AgentTicket> tickets = <AgentTicket>[].obs;
  final RxBool ticketsLoading = false.obs;
  final RxString ticketsError = ''.obs;
  /// The ticket the next chat message joins (variant A); null — the message starts a new ticket.
  final Rxn<CurrentTicket> currentTicket = Rxn<CurrentTicket>();
  final RxBool startingNewTicket = false.obs;
  /// The question the chat is about (task 43): its ticket, null — none yet (or only a waiting draft).
  final Rxn<AgentTicket> chatTicket = Rxn<AgentTicket>();
  /// The client wrote, the bridge waits a moment before passing it on (Ticket Draft).
  final RxBool chatDraft = false.obs;
  /// The chat tab shows «История» instead of the chat.
  final RxBool showHistory = false.obs;
  bool _chatLoaded = false;
  /// The event stream to the bridge is open (sidebar "Подключён к серверу").
  final RxBool online = false.obs;
  /// Technician messages that arrived while the chat was not on screen.
  final RxInt unreadChat = 0.obs;
  bool _chatVisible = false;
  /// «Написать в IT прямо сейчас» on the waiting screen (task 41): the chat is open while the PC waits.
  final RxBool waitingChatOpen = false.obs;
  /// The client clicked a notification: the window shows the chat and clears this.
  final RxBool chatRequested = false.obs;
  bool _closed = false;
  Timer? _reconnectTimer;
  // A cancelled stream can still be waiting for its HTTP answer; only the latest one may report "open".
  int _sseGen = 0;

  Timer? _pollTimer;
  StreamSubscription? _sseSub;
  int _pollInterval = 10; // seconds
  /// Bumped by stopPolling: a status answer that arrives after it is ignored.
  int _pollGen = 0;
  int _pollElapsed = 0;
  int _lastMessageId = 0;

  @override
  void onInit() {
    super.onInit();
    _initPeerId();
  }

  Future<void> _initPeerId() async {
    peerId.value = await getPeerId();
    await loadPersistedState();
  }

  Future<void> loadPersistedState() async {
    final prefs = await SharedPreferences.getInstance();
    final lastBuild = prefs.getInt('yp_build');
    if (lastBuild != null && lastBuild < kYpBuild) _note('Агент обновлён (сборка $kYpBuild)', NoteTone.good);
    await prefs.setInt('yp_build', kYpBuild);
    await _loadBanners();
    consentCheckedVersion.value = prefs.getInt('yp_consent_checked') ?? 0;
    contactPromptDismissed.value = prefs.getBool('yp_contact_prompt_dismissed') ?? false;
    final savedStep = prefs.getString('yp_step');
    if (savedStep == null) {
      loadConsent();
      // Task 42: the RustDesk service may have connected this PC already (GPO key) — no INN to type then.
      await adoptServerRegistration();
      return;
    }
    newCompanyInn.value = prefs.getString('yp_inn') ?? '';
    companyName.value = prefs.getString('yp_company') ?? '';
    entityId.value = prefs.getInt('yp_entity_id') ?? 0;
    contactName.value = prefs.getString('yp_contact_name') ?? '';
    branchName.value = prefs.getString('yp_branch_name') ?? '';
    branches.assignAll((prefs.getStringList('yp_branches') ?? const [])
        .map((b) => b.split('\t'))
        .where((p) => p.length == 2 && int.tryParse(p[0]) != null)
        .map((p) => BranchInfo(id: int.parse(p[0]), name: p[1])));
    step.value = SetupStep.values.firstWhere((s) => s.name == savedStep, orElse: () => SetupStep.inn);
    if (const [SetupStep.inn, SetupStep.contact, SetupStep.needsClarification, SetupStep.newCompany]
        .contains(step.value)) {
      loadConsent();
    }
    if (step.value == SetupStep.waiting || step.value == SetupStep.newCompanyPending ||
        step.value == SetupStep.rejected) {
      startPolling();
    }
    // A waiting PC with a known company may already have written to the IT department: listen for replies.
    if (step.value == SetupStep.waiting) connectSse();
    if (step.value == SetupStep.confirmed) {
      connectSse();
      loadTickets();
      refreshIdentity();
    }
    if (step.value == SetupStep.waiting || step.value == SetupStep.confirmed) {
      // After a reboot or a power cut at a branch every PC starts together: spread the first report.
      startSysinfoReports(firstDelay: config.startupDelay(_random));
    }
  }

  Future<void> persistState() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('yp_step', step.value.name);
    await prefs.setString('yp_company', companyName.value);
    await prefs.setInt('yp_entity_id', entityId.value);
    await prefs.setString('yp_contact_name', contactName.value);
    await prefs.setString('yp_branch_name', branchName.value);
    await prefs.setString('yp_inn', newCompanyInn.value);
    await prefs.setStringList('yp_branches', [for (final b in branches) '${b.id}\t${b.name}']);
  }

  /// Task 42: a PC the RustDesk service already connected with the branch's GPO key — straight to the
  /// home screen; consent and the employee's name are asked there. Offline or unknown: the INN screen.
  Future<void> adoptServerRegistration() async {
    try {
      final id = await _ensurePeerId();
      if (await AgentSecret.get() == null) {
        // Confirmed by the service: the window's key is still free (404 — not registered, 409 — taken).
        final secret = await bridgeClient.enroll(id);
        if (secret != null) await AgentSecret.save(secret);
      }
      final s = await bridgeClient.deviceStatus(id);
      if (s.status != 'confirmed' || step.value != SetupStep.inn) return;
      await _becomeConfirmed(s);
    } catch (_) {
      // 404 device_not_found (not registered yet) or offline: the client registers by INN
    }
  }

  /// The PC is connected: chat, tickets, reports.
  Future<void> _becomeConfirmed(DeviceStatus s) async {
    step.value = SetupStep.confirmed;
    waitingChatOpen.value = false;
    stopPolling();
    connectSse();
    loadTickets();
    if (!_reporting) startSysinfoReports();
    _lastIdentityRefresh = _clock();
    await applyStatus(s);
    checkAccessNow?.call();
  }

  /// «Как к вам обращаться?» is shown: connected without a name and not skipped.
  bool get askContact => contactMissing.value && !contactPromptDismissed.value && step.value == SetupStep.confirmed;

  /// Name and/or phone (+7XXXXXXXXXX) of the employee at a PC connected without them; false — not saved.
  Future<bool> saveContact({String? name, String? phone}) async {
    contactSaving.value = true;
    try {
      await bridgeClient.saveContact(await _ensurePeerId(), name: name?.trim(), phone: phone);
      contactMissing.value = false;
      if (name != null && name.trim().isNotEmpty) contactName.value = name.trim();
      await persistState();
      refreshIdentity(); // the GLPI contact's own spelling when the phone matched
      return true;
    } catch (_) {
      return false;
    } finally {
      contactSaving.value = false;
    }
  }

  /// «Позже»: not asked again on this PC; the technicians see «Контакт не указан» in the panel.
  Future<void> skipContact() async {
    contactPromptDismissed.value = true;
    (await SharedPreferences.getInstance()).setBool('yp_contact_prompt_dismissed', true);
  }

  // ── Consent to personal data processing (task 33) ──────────────────────────

  /// Read the current consent text; offline — try again on the next attempt.
  Future<void> loadConsent() async {
    try {
      consent.value = await bridgeClient.fetchConsent();
    } catch (_) {}
  }

  /// Registration may go on: no consent is required, or the client ticked the current version.
  bool get consentOk {
    final c = consent.value;
    return c == null || !c.required || consentCheckedVersion.value == c.version;
  }

  Future<void> setConsentChecked(bool checked) async {
    consentCheckedVersion.value = checked ? (consent.value?.version ?? 0) : 0;
    if (checked) consentAskAgain.value = false;
    try {
      (await SharedPreferences.getInstance()).setInt('yp_consent_checked', consentCheckedVersion.value);
    } catch (_) {}
  }

  /// The version to send with a registration request: only one the client ticked.
  int? get _consentVersionToSend {
    final v = consentCheckedVersion.value;
    return v > 0 ? v : null;
  }

  /// 422 consent_required: the text changed or the tick was lost — show it and ask again.
  Future<void> _askConsentAgain() async {
    await loadConsent();
    await setConsentChecked(false);
    consentAskAgain.value = true;
    error.value = 'Отметьте согласие на обработку персональных данных — без него мы не можем подключить компьютер.';
  }

  bool _consentMissing() {
    if (consentOk) return false;
    error.value = 'Отметьте согласие на обработку персональных данных.';
    return true;
  }

  /// A registered PC whose accepted version is not the current one gets the modal dialog.
  void _checkConsent(DeviceStatus s) {
    consentToAccept.value = s.consent.needsAcceptance ? s.consent : null;
  }

  /// «Принимаю» in the dialog: 204 closes it; 409 — the text changed meanwhile, show the new one.
  Future<bool> acceptConsent() async {
    final c = consentToAccept.value;
    if (c == null) return true;
    consentSaving.value = true;
    consentError.value = '';
    try {
      await bridgeClient.acceptConsent(await _ensurePeerId(), c.version);
      consentToAccept.value = null;
      return true;
    } on BridgeException catch (e) {
      if (e.statusCode == 409) {
        consentError.value = 'Текст согласия обновился. Прочитайте новую редакцию и подтвердите ещё раз.';
        try {
          _checkConsent(await bridgeClient.deviceStatus(await _ensurePeerId()));
        } catch (_) {}
      } else {
        consentError.value = 'Не удалось сохранить согласие. Проверьте интернет и попробуйте ещё раз.';
      }
    } catch (_) {
      consentError.value = 'Не удалось сохранить согласие. Проверьте интернет и попробуйте ещё раз.';
    } finally {
      consentSaving.value = false;
    }
    return false;
  }

  // ── Banners (task 36) ───────────────────────────────────────────────────────

  Future<void> _loadBanners() async {
    try {
      closedBanners.assignAll(await _bannerStore.closed());
      if (banners.isEmpty) banners.assignAll(await _bannerStore.lastList());
    } catch (_) {}
  }

  /// Outage notices first, then promos the client has not closed.
  List<AgentBanner> get shownBanners => visibleBanners(banners, closedBanners);

  void _setBanners(List<AgentBanner> list) {
    String enc(List<AgentBanner> l) => l.map((b) => b.toJson().toString()).join('|');
    if (enc(list) == enc(banners)) return;
    banners.assignAll(list);
    _bannerStore.saveList(list).catchError((_) {});
  }

  Future<void> closeBanner(AgentBanner b) async {
    if (!b.canClose) return;
    closedBanners.add(b.key);
    try {
      closedBanners.assignAll(await _bannerStore.close(b, banners));
    } catch (_) {}
  }

  /// The home page showed [b]: one impression per banner per day per PC; failures are silent.
  Future<void> bannerShown(AgentBanner b) async {
    try {
      if (await _bannerStore.markImpression(b.id, _clock())) {
        await bridgeClient.bannerEvent(await _ensurePeerId(), b.id, 'impression');
      }
    } catch (_) {}
  }

  Future<void> bannerClicked(AgentBanner b) async {
    try {
      await bridgeClient.bannerEvent(await _ensurePeerId(), b.id, 'click');
    } catch (_) {}
  }

  Future<Uint8List?> bannerImage(AgentBanner b) => _bannerImages.load(b);

  // On first launch RustDesk may still be generating the ID when onInit runs.
  Future<String> _ensurePeerId() async {
    if (peerId.value.isEmpty) peerId.value = await getPeerId();
    return peerId.value;
  }

  Future<void> submitInn(String inn) async {
    error.value = '';
    if (consent.value == null) await loadConsent();
    if (_consentMissing()) return;
    isLoading.value = true;
    try {
      await _ensurePeerId();
      final result = await bridgeClient.identifyCompany(inn.trim(), peerId.value);
      companyName.value = result.companyName;
      entityId.value = result.entityId;
      branches.assignAll(result.branches);
      step.value = SetupStep.contact;
      await persistState();
    } on BridgeException catch (e) {
      if (e.statusCode == 404) {
        // Not a dead end (task 34): the client leaves a connection request with this INN.
        newCompanyInn.value = inn.trim();
        step.value = SetupStep.newCompany;
        await persistState();
      } else {
        error.value = 'Ошибка: ${e.detail}';
      }
    } catch (e) {
      error.value = 'Нет соединения с сервером.';
    } finally {
      isLoading.value = false;
    }
  }

  /// [branchId] — picked from [branches]; [branchText] — typed in when theirs is not in the list (task 42).
  Future<void> submitContact({String? phone, String? name, int? branchId, String? branchText}) async {
    error.value = '';
    if (_consentMissing()) return;
    isLoading.value = true;
    try {
      await _ensurePeerId();
      final result = await bridgeClient.identifyContact(
        peerId: peerId.value,
        entityId: entityId.value,
        phone: phone?.trim(),
        name: name?.trim(),
        consentVersion: _consentVersionToSend,
        branchId: branchId,
        branchText: branchText?.trim(),
      );
      if (result.status == 'confirmed') {
        // Task 42: the INN and the branch are enough — no technician to wait for.
        DeviceStatus? s;
        try {
          s = await bridgeClient.deviceStatus(peerId.value);
        } catch (_) {}
        await _becomeConfirmed(s ?? DeviceStatus(status: 'confirmed'));
      } else if (result.status == 'needs_clarification') {
        clarificationHint.value = result.hint ?? '';
        step.value = SetupStep.needsClarification;
      } else if (result.status == 'rejected') {
        // Task 41: the bridge takes a rejected PC back to the queue only some minutes after the rejection.
        step.value = SetupStep.rejected;
        error.value = 'Подключение отклонено совсем недавно. Попробуйте ещё раз через 10 минут или позвоните нам.';
        startPolling();
      } else {
        step.value = SetupStep.waiting;
        startPolling();
        connectSse();
        startSysinfoReports();
      }
      await persistState();
    } on BridgeException catch (e) {
      if (e.statusCode == 422 && e.detail == 'company_not_identified') {
        // Saved company is unknown to the bridge (e.g. an old registration): start over.
        step.value = SetupStep.inn;
        entityId.value = 0;
        companyName.value = '';
        error.value = 'Организация не определена. Введите ИНН ещё раз.';
        await persistState();
        return;
      }
      if (e.statusCode == 422 && e.detail == 'consent_required') {
        await _askConsentAgain();
        return;
      }
      if (e.statusCode == 422 && e.detail == 'branch_not_in_company') {
        // The company's branches changed while the screen was open: back to the INN for a fresh list.
        error.value = 'Список филиалов изменился. Введите ИНН ещё раз.';
        step.value = SetupStep.inn;
        branches.clear();
        await persistState();
        return;
      }
      error.value = 'Ошибка: ${e.detail}';
    } catch (e) {
      error.value = 'Нет соединения с сервером.';
    } finally {
      isLoading.value = false;
    }
  }

  /// «Отправить заявку» for an unknown INN (task 34): name and phone (+7XXXXXXXXXX) of the client.
  Future<void> submitNewCompany({required String name, required String phone}) async {
    error.value = '';
    if (_consentMissing()) return;
    isLoading.value = true;
    try {
      final status = await bridgeClient.requestNewCompany(
        peerId: await _ensurePeerId(),
        inn: newCompanyInn.value,
        name: name.trim(),
        phone: phone,
        consentVersion: _consentVersionToSend,
      );
      // A connection request the technicians rejected stays rejected: back to that screen (task 41).
      step.value = status == 'rejected' ? SetupStep.rejected : SetupStep.newCompanyPending;
      await persistState();
      startPolling();
    } on BridgeException catch (e) {
      if (e.statusCode == 422 && e.detail == 'consent_required') {
        await _askConsentAgain();
      } else {
        error.value = 'Не удалось отправить заявку (${e.detail}). Попробуйте ещё раз или позвоните: $kYpHotlinePhone';
      }
    } catch (_) {
      error.value = 'Нет соединения с сервером.';
    } finally {
      isLoading.value = false;
    }
  }

  /// «Изменить ИНН» on the connection request form.
  Future<void> backToInn() async {
    error.value = '';
    step.value = SetupStep.inn;
    await persistState();
  }

  bool _reporting = false;

  /// Send the hardware snapshot (and the PC assessment) now — or after [firstDelay] — and then on the
  /// intervals the bridge set; failures only wait for the next round.
  void startSysinfoReports({Duration firstDelay = Duration.zero}) {
    if (collectSysinfo == null) return;
    _reporting = true;
    _sysinfoTimer?.cancel();
    _healthTimer?.cancel();
    _sysinfoTimer = Timer(firstDelay, () {
      reportSysinfo();
      _scheduleReports();
    });
  }

  void _scheduleReports() {
    _sysinfoTimer?.cancel();
    _healthTimer?.cancel();
    if (!_reporting || paused) return;
    _sysinfoTimer = Timer.periodic(PollConfig.jittered(config.sysinfo, _random), (_) => _sendSnapshot());
    _healthTimer = Timer.periodic(PollConfig.jittered(config.health, _random), (_) => _sendHealthNow());
  }

  /// New intervals or the pause from the bridge: reschedule only when something changed.
  void applyConfig(PollConfig c) {
    final changed = !c.sameSchedule(config);
    config = c;
    _setBanners(c.banners);
    if (changed && _reporting) _scheduleReports();
  }

  Future<void> reportSysinfo() async {
    await _sendSnapshot();
    // Separately, after the snapshot: its slower probes must never cost the bridge the snapshot.
    await _sendHealthNow();
  }

  Future<void> _sendSnapshot() async {
    if (paused) return;
    try {
      final report = await collectSysinfo?.call();
      if (report != null) await bridgeClient.reportSysinfo(await _ensurePeerId(), report);
    } catch (_) {}
  }

  Future<void> _sendHealthNow() async {
    if (paused) return;
    try {
      final health = await collectHealth?.call();
      if (health != null) await sendHealth(health);
    } catch (_) {}
  }

  /// Also called by the "Мой компьютер" page after a manual check, so the panel sees it at once.
  Future<void> sendHealth(Map<String, dynamic> health) async {
    try {
      await bridgeClient.reportHealth(await _ensurePeerId(), health);
    } catch (_) {}
  }

  /// A rejected PC still asks now and then: the technician may have made a mistake (task 41).
  static const rejectedPollInterval = Duration(minutes: 10);

  bool get isPolling => _pollTimer?.isActive ?? false;

  /// Task 44: show «Обновление компьютера» and its button (the company may switch offers off in the panel).
  bool get upgradeOffers => config.upgradeOffers;

  Future<String> requestUpgrade() async => bridgeClient.requestUpgrade(await _ensurePeerId());

  Future<DateTime?> upgradeRequestSentAt() async {
    try {
      return await bridgeClient.upgradeRequestSentAt(await _ensurePeerId());
    } catch (_) {
      return null;
    }
  }

  void startPolling() {
    _pollTimer?.cancel();
    _pollElapsed = 0;
    _pollInterval = 10;
    _poll();
  }

  /// One status check now (the timer goes on from it).
  Future<void> pollNow() => _poll();

  void stopPolling() {
    _pollGen++;
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  void _scheduleNextPoll() {
    _pollTimer?.cancel();
    if (step.value == SetupStep.rejected) {
      _pollTimer = Timer(rejectedPollInterval, _poll);
      return;
    }
    _pollElapsed += _pollInterval;
    if (_pollElapsed >= 600) {
      _pollInterval = 60;
    } else if (_pollElapsed >= 120) {
      _pollInterval = 30;
    }
    _pollTimer = Timer(Duration(seconds: _pollInterval), _poll);
  }

  Future<void> _poll() async {
    _pollTimer?.cancel();
    _pollGen++; // only the latest status request may act
    if (step.value != SetupStep.waiting && step.value != SetupStep.newCompanyPending &&
        step.value != SetupStep.rejected) {
      return;
    }
    final gen = _pollGen;
    try {
      final status = await bridgeClient.deviceStatus(await _ensurePeerId());
      // «Попробовать снова», a reset or another poll got in meanwhile: this answer is stale.
      if (gen != _pollGen) return;
      if (status.status == 'confirmed') {
        await _becomeConfirmed(status);
      } else if (status.status == 'rejected') {
        if (step.value != SetupStep.rejected) {
          step.value = SetupStep.rejected;
          waitingChatOpen.value = false;
          _closeSse();
          await persistState();
        }
        if (gen == _pollGen) _scheduleNextPoll();
      } else if (step.value == SetupStep.rejected && status.status == 'pending') {
        // Sent back to the queue (re-registered, or the technician changed their mind).
        step.value = SetupStep.waiting;
        await persistState();
        connectSse();
        if (!_reporting) startSysinfoReports();
        startPolling();
      } else {
        _checkConsent(status);
        await _followPending(status.status);
        if (gen == _pollGen) _scheduleNextPoll();
      }
    } on BridgeException catch (e) {
      if (gen != _pollGen) return;
      if (isRegistrationForgotten(e)) {
        await forgetRegistration();
      } else {
        _scheduleNextPoll();
      }
    } catch (_) {
      if (gen == _pollGen) _scheduleNextPoll();
    }
  }

  /// pending_new_company ↔ pending: a technician linked the request to a company in GLPI, or the
  /// bridge still has the request — show the matching waiting screen.
  Future<void> _followPending(String status) async {
    if (status == 'pending_new_company' && step.value != SetupStep.newCompanyPending) {
      step.value = SetupStep.newCompanyPending;
      await persistState();
    } else if (status == 'pending' && step.value == SetupStep.newCompanyPending) {
      step.value = SetupStep.waiting;
      await persistState();
      if (!_reporting) startSysinfoReports();
    }
  }

  /// Names from a confirmed device's status; empty values never wipe what was saved.
  Future<void> applyStatus(DeviceStatus s) async {
    _checkConsent(s);
    if (s.contactName.isNotEmpty) contactName.value = s.contactName;
    if (s.companyName.isNotEmpty) companyName.value = s.companyName;
    if (s.branchName.isNotEmpty) branchName.value = s.branchName;
    contactMissing.value = s.contactMissing;
    await persistState();
  }

  /// On start: the technician may have fixed the name or moved the PC to another branch.
  Future<void> refreshIdentity() async {
    _lastIdentityRefresh = _clock();
    try {
      final s = await bridgeClient.deviceStatus(await _ensurePeerId());
      if (s.status == 'confirmed') await applyStatus(s);
    } on BridgeException catch (e) {
      if (isRegistrationForgotten(e)) await forgetRegistration();
    } catch (_) {
      // offline: keep the saved names
    }
  }

  /// The bridge no longer knows this PC: an admin pressed «Сбросить регистрацию» in the panel (the
  /// RustDesk ID survives a reinstall, so the bridge would otherwise keep the old employee).
  static bool isRegistrationForgotten(BridgeException e) => e.statusCode == 404 && e.detail == 'device_not_found';

  /// Forget the employee, company and agent key and start over from the INN screen.
  Future<void> forgetRegistration() async {
    if (step.value != SetupStep.confirmed && step.value != SetupStep.waiting &&
        step.value != SetupStep.newCompanyPending && step.value != SetupStep.rejected) {
      return; // already registering: nothing to forget
    }
    stopPolling();
    _closeSse();
    waitingChatOpen.value = false;
    _reporting = false;
    _sysinfoTimer?.cancel();
    _healthTimer?.cancel();
    messages.clear();
    tickets.clear();
    currentTicket.value = null;
    chatTicket.value = null;
    chatDraft.value = false;
    _chatLoaded = false;
    unreadChat.value = 0;
    contactName.value = '';
    companyName.value = '';
    branchName.value = '';
    entityId.value = 0;
    newCompanyInn.value = '';
    branches.clear();
    contactMissing.value = false;
    contactPromptDismissed.value = false;
    await AgentSecret.forget();
    final prefs = await SharedPreferences.getInstance();
    for (final k in const ['yp_step', 'yp_company', 'yp_entity_id', 'yp_contact_name', 'yp_branch_name', 'yp_inn',
        'yp_branches', 'yp_contact_prompt_dismissed']) {
      await prefs.remove(k);
    }
    step.value = SetupStep.inn;
    loadConsent();
  }

  /// «Попробовать снова» on the rejected screen: register again from the INN; the technicians see the
  /// PC in «Ожидают подтверждения» once more.
  Future<void> retryAfterRejection() async {
    if (step.value != SetupStep.rejected) return;
    stopPolling();
    error.value = '';
    step.value = SetupStep.inn;
    await persistState();
    loadConsent();
  }

  // ── The chat while the PC waits for confirmation (task 41) ─────────────────

  /// The bridge files tickets for a waiting PC whose company is known; replies come over the stream.
  void openWaitingChat() {
    if (step.value != SetupStep.waiting) return;
    waitingChatOpen.value = true;
    if (_sseSub == null) connectSse();
  }

  void closeWaitingChat() => waitingChatOpen.value = false;

  /// The client clicked a technician-reply notification.
  void requestOpenChat() {
    if (step.value == SetupStep.confirmed) chatRequested.value = true;
    if (step.value == SetupStep.waiting) openWaitingChat();
  }

  void _closeSse() {
    _sseGen++;
    _reconnectTimer?.cancel();
    _sseSub?.cancel();
    _sseSub = null;
    online.value = false;
  }

  /// The window came to the front: re-read the status at most once an hour (a new consent text is
  /// asked for at the next opening, task 33).
  void refreshIdentityIfStale() {
    final last = _lastIdentityRefresh;
    if (step.value != SetupStep.confirmed) return;
    if (last != null && _clock().difference(last) < const Duration(hours: 1)) return;
    refreshIdentity();
  }

  void connectSse() {
    _reconnectTimer?.cancel();
    _sseSub?.cancel();
    final gen = ++_sseGen;
    _sseSub = sseClient.subscribe(peerId.value, onOpen: () {
      if (gen == _sseGen && !_closed) _onSseOpen();
    }).listen(
      handleEvent,
      onError: (_) => _onSseLost(),
      onDone: _onSseLost, // the bridge restarted: the stream just ends
      cancelOnError: true, // so an error is not followed by onDone (one reconnect, not two)
    );
  }

  void _onSseOpen() {
    online.value = true;
    _syncChat();
    loadTickets(); // ticket events sent while offline are not replayed
    refreshIdentity(); // the registration may have been reset while the stream was down
  }

  /// The chat from the bridge once (it survives restarts there), then what came while offline.
  Future<void> _syncChat() async {
    final loaded = await loadChat();
    if (!loaded) await refreshCurrentTicket(); // an older bridge: only the «current ticket»
    await fetchMissedMessages();
  }

  /// The bridge's chat: on the first connect it fills the (empty) chat, later only the question's state.
  /// [replace] — «Другой вопрос» or «Продолжить в чате»: the chat becomes what the bridge has.
  Future<bool> loadChat({bool replace = false}) async {
    final ChatState state;
    try {
      state = await bridgeClient.getChat(await _ensurePeerId());
    } catch (_) {
      return false; // an older bridge (404) or offline
    }
    _applyChat(state, replace: replace || !_chatLoaded);
    _chatLoaded = true;
    return true;
  }

  void _applyChat(ChatState state, {required bool replace}) {
    chatTicket.value = state.ticket;
    chatDraft.value = state.draft;
    final t = state.ticket;
    currentTicket.value = t != null && t.status < 5 ? CurrentTicket(id: t.id, title: t.title) : null;
    if (!replace) return;
    final fromBridge = [for (final m in state.messages) ChatMessage.fromBridge(m, time: chatTime(m.localTime))];
    final known = {for (final m in fromBridge) m.id};
    // Messages that came live before the answer (with ids the bridge did not list) stay after its history.
    final live = messages.where((m) => m.id != null && !known.contains(m.id) && m.kind == ChatKind.text).toList();
    messages.assignAll([...fromBridge, ...live]);
    for (final m in state.messages) {
      if (m.sender != 'client' && m.id > _lastMessageId) _lastMessageId = m.id;
    }
    if (t != null && t.awaitsConfirmation) {
      messages.add(ChatMessage(content: '', isOutgoing: true, time: '', kind: ChatKind.solve, ticket: t));
    }
  }

  /// «История»: a page of one question's messages, oldest first.
  Future<HistoryPage> ticketHistory(int ticketId, {int? before}) async =>
      bridgeClient.getTicketMessages(await _ensurePeerId(), ticketId, before: before);

  /// «Продолжить в чате»: an open question from «История» becomes the chat. Null when done, else
  /// what to tell the client.
  Future<String?> continueTicket(AgentTicket t) async {
    try {
      _applyChat(await bridgeClient.continueTicket(await _ensurePeerId(), t.id), replace: true);
    } on BridgeException catch (e) {
      if (e.detail.contains('draft_pending')) {
        return 'Сейчас передаём ваш новый вопрос в IT-отдел. Попробуйте через несколько секунд.';
      }
      if (e.detail.contains('ticket_closed')) return 'Этот вопрос уже решён.';
      return 'Не получилось. Попробуйте ещё раз.';
    } catch (_) {
      return 'Не получилось. Проверьте интернет и попробуйте ещё раз.';
    }
    _chatLoaded = true;
    showHistory.value = false;
    return null;
  }

  Future<void> refreshCurrentTicket() async {
    try {
      currentTicket.value = await bridgeClient.currentTicket(await _ensurePeerId());
    } catch (_) {
      // an older bridge or offline: no strip
    }
  }

  /// «Новая заявка»: the open ticket stays with the technician, the next message starts another one.
  Future<bool> startNewTicket() async {
    final t = currentTicket.value;
    if (t == null || startingNewTicket.value) return false;
    startingNewTicket.value = true;
    try {
      await bridgeClient.startNewTicket(await _ensurePeerId());
    } catch (_) {
      _note('Не получилось начать новый вопрос. Попробуйте ещё раз.', NoteTone.muted);
      return false;
    } finally {
      startingNewTicket.value = false;
    }
    currentTicket.value = null;
    chatTicket.value = null;
    messages.clear(); // the previous question stays in «История»
    _note('Опишите новый вопрос — передадим его в IT-отдел. Ответы по прежнему вопросу тоже придут сюда',
        NoteTone.muted);
    return true;
  }

  void _trackCurrentTicket(AgentTicket t, bool created) {
    final current = currentTicket.value;
    if (created || chatTicket.value?.id == t.id) {
      chatTicket.value = t;
      if (created) chatDraft.value = false;
    }
    if (created) {
      currentTicket.value = CurrentTicket(id: t.id, title: t.title);
    } else if (t.status >= 5) {
      if (current?.id == t.id) currentTicket.value = null;
    } else if (current == null) {
      refreshCurrentTicket(); // reopened: ask the bridge whether it is the current one again
    }
  }

  void _onSseLost() {
    online.value = false;
    _reconnectTimer?.cancel();
    if (_closed) return;
    _reconnectTimer = Timer(nextReconnectDelay(), () {
      if (!_closed && (step.value == SetupStep.confirmed || step.value == SetupStep.waiting)) connectSse();
    });
  }

  /// Technician messages the bridge kept while the agent was offline or reconnecting.
  Future<void> fetchMissedMessages() async {
    try {
      final missed = await bridgeClient.getMessages(peerId.value, since: 0);
      for (final m in missed) {
        _addBridgeMessage(m);
      }
    } catch (_) {
      // the next reconnect tries again
    }
  }

  int _firstTechnicianMessageAfter(int id) => messages.indexWhere((m) {
        final other = m.id;
        return other != null && other > id;
      });

  /// The home page tells the controller whether the chat tab is on screen.
  void setChatVisible(bool visible) {
    _chatVisible = visible;
    if (visible) unreadChat.value = 0;
  }

  /// One SSE event: a technician's chat message, or a ticket status change.
  void handleEvent(Map<String, dynamic> event) {
    if (event['type'] == 'registration_reset') {
      forgetRegistration();
      return;
    }
    if (event['type'] == 'access_changed') {
      checkAccessNow?.call();
      return;
    }
    if (event['type'] == 'ticket') {
      onTicketEvent(AgentTicket.fromJson(event['ticket'] as Map<String, dynamic>), created: event['created'] == true);
      return;
    }
    final id = event['id'];
    if (id is int) {
      _addBridgeMessage(AgentMessage.fromJson({...event, 'created_at': event['created_at'] ?? ''}));
    } else {
      _addTechnicianMessage(null, event['content'] as String? ?? '');
    }
  }

  /// A technician reply or an assistant question, live or fetched after a reconnect.
  void _addBridgeMessage(AgentMessage m) {
    final chat = chatTicket.value;
    var context = '';
    if (m.ticketId != null && chat != null && m.ticketId != chat.id) {
      final other = tickets.firstWhereOrNull((t) => t.id == m.ticketId);
      context = other == null || other.title.isEmpty ? 'По прежнему вопросу' : 'По вопросу «${other.title}»';
    }
    final msg = ChatMessage.fromBridge(m, time: _nowTime(), context: context);
    if (m.sender == 'assistant') chatDraft.value = true;
    _addTechnicianMessage(m.id, m.content, msg);
  }

  void _addTechnicianMessage(int? id, String content, [ChatMessage? shown]) {
    // A missed message fetched on reconnect can also arrive live, or be in the chat loaded on start.
    if (id != null && messages.any((m) => m.id == id)) {
      bridgeClient.ackMessage(peerId.value, id).catchError((_) {});
      return;
    }
    final msg = shown ?? ChatMessage(id: id, content: content, isOutgoing: true, time: _nowTime());
    // A missed message fetched on reconnect goes before technician messages that are newer than it.
    final newer = id == null ? -1 : _firstTechnicianMessageAfter(id);
    if (newer < 0) {
      messages.add(msg);
    } else {
      messages.insert(newer, msg);
    }
    if (!_chatVisible) {
      unreadChat.value++;
      onAttention?.call(ChatAttention(AttentionKind.message, content));
    }
    if (id != null) {
      _lastMessageId = id > _lastMessageId ? id : _lastMessageId;
      bridgeClient.ackMessage(peerId.value, id).catchError((_) {});
    }
  }

  void _note(String text, [NoteTone tone = NoteTone.info]) =>
      messages.add(ChatMessage(content: text, isOutgoing: true, time: _nowTime(), kind: ChatKind.note, tone: tone));

  void _upsertTicket(AgentTicket t) {
    final i = tickets.indexWhere((x) => x.id == t.id);
    if (i < 0) {
      tickets.insert(0, t);
    } else {
      tickets[i] = t;
    }
  }

  void onTicketEvent(AgentTicket t, {bool created = false}) {
    _upsertTicket(t);
    _trackCurrentTicket(t, created);
    final who = t.technician.isEmpty ? '' : ' · ${t.technician}';
    if (created) {
      _note('Передали в IT-отдел');
      return;
    }
    // The chat's own question needs no name; another one is told by its title (no GLPI numbers).
    final which = chatTicket.value?.id == t.id || t.title.isEmpty ? 'Вопрос' : 'Вопрос «${t.title}»';
    switch (t.status) {
      case 2:
      case 3:
        _note('$which взят в работу$who');
        break;
      case 4:
        _note('Техник ждёт вашего ответа$who');
        break;
      case 5:
        _note('$which отмечен как решённый', NoteTone.good);
        _removeCards(t.id);
        messages.add(ChatMessage(content: '', isOutgoing: true, time: _nowTime(), kind: ChatKind.solve, ticket: t));
        if (!_chatVisible) {
          onAttention?.call(ChatAttention(AttentionKind.solved, 'Заявка #${t.id} «${t.title}» решена? Подтвердите в чате.'));
        }
        break;
      case 6:
        _note('$which закрыт', NoteTone.muted);
        break;
    }
  }

  void _removeCards(int ticketId) =>
      messages.removeWhere((m) => (m.kind == ChatKind.solve || m.kind == ChatKind.rate) && m.ticket?.id == ticketId);

  Future<void> loadTickets({bool refresh = false}) async {
    ticketsLoading.value = true;
    ticketsError.value = '';
    try {
      tickets.assignAll(await bridgeClient.getTickets(await _ensurePeerId(), refresh: refresh));
    } catch (_) {
      ticketsError.value = 'Не удалось загрузить историю. Проверьте интернет и попробуйте ещё раз.';
    } finally {
      ticketsLoading.value = false;
    }
  }

  /// "Проблема решена?" — yes closes the ticket and asks for a rating, no reopens it.
  Future<bool> answerSolution(AgentTicket t, {required bool accepted, String comment = ''}) async {
    try {
      await bridgeClient.answerSolution(await _ensurePeerId(), t.id, accepted: accepted, comment: comment);
    } catch (_) {
      _note('Не удалось отправить ответ. Попробуйте ещё раз.', NoteTone.muted);
      return false;
    }
    _removeCards(t.id);
    if (accepted) {
      final closed = t.copyWith(status: 6, statusLabel: 'Закрыта', isOpen: false);
      _upsertTicket(closed);
      if (chatTicket.value?.id == t.id) chatTicket.value = closed;
      messages.add(ChatMessage(content: 'Да, всё работает', isOutgoing: false, time: _nowTime()));
      messages.add(ChatMessage(content: '', isOutgoing: true, time: _nowTime(), kind: ChatKind.rate, ticket: closed));
    } else {
      final reopened = t.copyWith(status: 2, statusLabel: 'В работе');
      _upsertTicket(reopened);
      if (chatTicket.value?.id == t.id) chatTicket.value = reopened;
      messages.add(ChatMessage(content: 'Нет, проблема осталась', isOutgoing: false, time: _nowTime()));
      _note('Вопрос снова в работе. Техник получил ваше сообщение — напишите, что осталось.');
    }
    return true;
  }

  Future<bool> rateTicket(AgentTicket t, int value, {String comment = ''}) async {
    try {
      await bridgeClient.rateTicket(await _ensurePeerId(), t.id, value, comment: comment);
    } catch (_) {
      _note('Не удалось сохранить оценку. Попробуйте ещё раз.', NoteTone.muted);
      return false;
    }
    _removeCards(t.id);
    _upsertTicket(t.copyWith(rating: value));
    _note('Спасибо! Оценка ${'★' * value} сохранена', NoteTone.good);
    return true;
  }

  void postponeRating(AgentTicket t) {
    _removeCards(t.id);
    _note('Оценить можно позже во вкладке «История»', NoteTone.muted);
  }

  /// Writing after the question was closed starts a new one: a divider, and the bridge's draft takes it.
  void _startQuestionIfNone() {
    final t = chatTicket.value;
    if (t != null && t.status >= 6) {
      chatTicket.value = null;
      _note('Новый вопрос', NoteTone.muted);
    }
    if (chatTicket.value == null) chatDraft.value = true;
  }

  Future<bool> sendScreenshot(Uint8List png) async {
    try {
      await bridgeClient.sendScreenshot(await _ensurePeerId(), png);
    } catch (_) {
      _note('Снимок не отправился. Попробуйте ещё раз.', NoteTone.muted);
      return false;
    }
    _startQuestionIfNone();
    messages.add(ChatMessage(content: 'Снимок экрана', isOutgoing: false, time: _nowTime(), image: png, screenshot: true));
    _note('Снимок отправлен в IT-отдел', NoteTone.muted);
    return true;
  }

  /// A file the client attached (📎, dropped, Ctrl+V): to the ticket's chat and GLPI, like a screenshot.
  Future<bool> sendFile(String name, Uint8List data) async {
    if (data.length > kAgentFileMaxBytes) {
      _note('Файл «$name» больше 25 МБ — отправьте его через облако или архивом поменьше.', NoteTone.muted);
      return false;
    }
    if (data.isEmpty) {
      _note('Файл «$name» пустой — отправлять нечего.', NoteTone.muted);
      return false;
    }
    try {
      await bridgeClient.sendFile(await _ensurePeerId(), name, data);
    } catch (_) {
      _note('Файл «$name» не отправился. Попробуйте ещё раз.', NoteTone.muted);
      return false;
    }
    _startQuestionIfNone();
    final picture = RegExp(r'\.(png|jpe?g|gif|bmp|webp)$', caseSensitive: false).hasMatch(name);
    messages.add(ChatMessage(content: '📎 $name', isOutgoing: false, time: _nowTime(), image: picture ? data : null));
    return true;
  }

  /// The bubble shows «отправляется…», then nothing (sent) or «Не отправлено · Повторить» (task 41).
  Future<bool> sendMessage(String content) async {
    if (content.trim().isEmpty) return false;
    _startQuestionIfNone();
    final msg = ChatMessage(content: content.trim(), isOutgoing: false, time: _nowTime(), sendState: SendState.sending);
    messages.add(msg);
    return _deliver(msg);
  }

  /// «Повторить» on a message that did not go: the same bubble, in its place.
  Future<bool> retryMessage(ChatMessage failed) async {
    final i = messages.indexOf(failed);
    if (i < 0 || failed.sendState != SendState.failed) return false;
    final msg = failed.withSendState(SendState.sending);
    messages[i] = msg;
    return _deliver(msg);
  }

  Future<bool> _deliver(ChatMessage msg) async {
    var ok = true;
    try {
      await bridgeClient.sendMessage(await _ensurePeerId(), msg.content);
    } catch (_) {
      ok = false;
    }
    final i = messages.indexOf(msg);
    if (i >= 0) messages[i] = msg.withSendState(ok ? SendState.sent : SendState.failed);
    return ok;
  }

  String _nowTime() {
    final now = DateTime.now();
    return '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
  }

  @override
  void onClose() {
    _closed = true;
    _sseGen++;
    _reconnectTimer?.cancel();
    stopPolling();
    _sysinfoTimer?.cancel();
    _healthTimer?.cancel();
    _sseSub?.cancel();
    _sseSub = null;
    super.onClose();
  }
}
