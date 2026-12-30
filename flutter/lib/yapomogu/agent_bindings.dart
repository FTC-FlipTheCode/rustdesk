import 'dart:async';
import 'dart:math';

import 'package:get/get.dart';
import 'bridge_client.dart';
import 'sse_client.dart';
import 'access_apply.dart';
import 'access_sync.dart';
import 'attention_native.dart';
import 'agent_controller.dart';
import 'build_info.dart';
import 'icon_refresh.dart';
import 'poll_config.dart';
import 'sysinfo_collector.dart';
import 'updater.dart';

// Call AgentBindings.init() once at app startup (in main.dart or desktop_home_page.dart initState)
class AgentBindings {
  static const bridgeUrl = 'https://agent.yapomogu.com';
  static bool _chatAsked = false;

  /// `<scheme>://yp-chat` from a notification (task 41): show the chat.
  static void openChatFromLink() {
    if (Get.isRegistered<AgentController>()) {
      Get.find<AgentController>().requestOpenChat();
    } else {
      _chatAsked = true;
    }
  }

  static void init(Future<String> Function() getPeerId) {
    if (Get.isRegistered<AgentController>()) return; // already initialized
    final client = BridgeClient(baseUrl: bridgeUrl);
    final sse = SseClient(baseUrl: bridgeUrl);
    final controller = Get.put(AgentController(
      bridgeClient: client,
      sseClient: sse,
      getPeerId: getPeerId,
      collectSysinfo: SysinfoCollector().collectReport,
      collectHealth: SysinfoCollector().collectHealth,
      onAttention: windowsChatNotifier().call,
    ), permanent: true);
    if (_chatAsked) controller.requestOpenChat(); // started by a click on a notification
    AgentUpdater(bridge: client, getPeerId: getPeerId, isPaused: () => controller.paused).start();
    IconRefresh.runOnce(kYpBuild); // after an update: drop Explorer's cached RustDesk icon
    final access = AccessSync(bridge: client, getPeerId: getPeerId, apply: applyAccessPlan,
        handOverServiceToken: handOverServiceToken, enforceClick: enforceClickApproval)
      ..start();
    controller.checkAccessNow = () => access.sync();
    ConfigWatcher(bridge: client, getPeerId: getPeerId, apply: controller.applyConfig).start();
  }
}

/// Task 25: read the intervals and the fleet pause from the bridge after a random startup delay,
/// then every `config_poll_s`. Without an answer the agent keeps what it has.
class ConfigWatcher {
  final BridgeClient bridge;
  final Future<String> Function() getPeerId;
  final void Function(PollConfig) apply;
  final Random _random = Random();
  Duration _every = PollConfig.defaults.configPoll;

  ConfigWatcher({required this.bridge, required this.getPeerId, required this.apply});

  void start() => Timer(PollConfig.defaults.startupDelay(_random), _tick);

  Future<void> _tick() async {
    try {
      final c = await bridge.fetchConfig(await getPeerId());
      _every = c.configPoll;
      apply(c);
    } catch (_) {}
    Timer(PollConfig.jittered(_every, _random), _tick);
  }
}
