import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_hbb/yapomogu/banners.dart';
import 'package:flutter_hbb/yapomogu/bridge_client.dart';
import 'package:flutter_hbb/yapomogu/sse_client.dart';
import 'package:flutter_hbb/yapomogu/agent_controller.dart';
import 'package:flutter_hbb/yapomogu/poll_config.dart';
import 'package:flutter_hbb/yapomogu/pages/banner_view.dart';
import 'package:flutter_hbb/yapomogu/theme.dart';

// Task 36: banners on the home screen.

Map<String, dynamic> _outage({int id = 1, bool closable = true}) => {
      'id': id, 'kind': 'outage', 'title': 'Не работает 1С', 'text': 'Чиним, до 15:00', 'link': null,
      'image_url': null, 'closable': closable, 'updated_at': '2026-12-20T10:00:00+06:00',
    };

Map<String, dynamic> _promo({int id = 2, String updated = '2026-12-20T09:00:00+06:00', String? link}) => {
      'id': id, 'kind': 'promo', 'title': 'Новые ноутбуки', 'text': 'Скидка 10 %', 'link': link,
      'image_url': '/api/device/p1/banner/$id/image', 'closable': true, 'updated_at': updated,
    };

AgentBanner _b(Map<String, dynamic> j) => AgentBanner.tryParse(j)!;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('outage banner text is readable (WCAG AA and more)', () {
    expect(contrastRatio(YpOutageColors.text, YpOutageColors.bg), greaterThanOrEqualTo(7));
    expect(contrastRatio(YpOutageColors.title, YpOutageColors.bg), greaterThanOrEqualTo(7));
  });

  group('parsing', () {
    test('config with banners; an older bridge sends none', () {
      final c = PollConfig.fromJson({'banners': [_outage(), _promo(), {'id': 3, 'kind': 'weird', 'title': 'x'}, 'junk']});
      expect(c.banners.map((b) => b.id), [1, 2]);
      expect(PollConfig.fromJson({}).banners, isEmpty);
    });
    test('an outage notice is never closable, a promo is when the admin allows it', () {
      expect(_b(_outage(closable: true)).canClose, isFalse);
      expect(_b(_promo()).canClose, isTrue);
      expect(_b({..._promo(), 'closable': false}).canClose, isFalse);
    });
  });

  group('links', () {
    test('only https on yapomogu.com and its subdomains', () {
      for (final ok in ['https://yapomogu.com/a', 'https://shop.yapomogu.com/x?y=1', 'https://YAPOMOGU.COM']) {
        expect(isAllowedBannerLink(ok), isTrue, reason: ok);
      }
      for (final bad in [null, '', 'http://yapomogu.com', 'https://yapomogu.com.evil.ru', 'https://evilyapomogu.com',
          'https://user@yapomogu.com', 'javascript:alert(1)', 'file:///C:/x', 'https://yapomogu.com:8443/',
          'ftp://yapomogu.com']) {
        expect(isAllowedBannerLink(bad), isFalse, reason: bad);
      }
    });
    test('a banner with a foreign link shows no link', () {
      expect(_b(_promo(link: 'https://evil.example/')).safeLink, isNull);
      expect(_b(_promo(link: 'https://yapomogu.com/sale')).safeLink, 'https://yapomogu.com/sale');
    });
  });

  group('visibleBanners', () {
    test('outage first; a closed promo is hidden until the admin edits it', () {
      final all = [_b(_promo()), _b(_outage())];
      expect(visibleBanners(all, {}).map((b) => b.id), [1, 2]);
      final closed = {_b(_promo()).key};
      expect(visibleBanners(all, closed).map((b) => b.id), [1]);
      final edited = [_b(_promo(updated: '2026-12-21T09:00:00+06:00')), _b(_outage())];
      expect(visibleBanners(edited, closed).map((b) => b.id), [1, 2]);
    });
    test('an outage stays even if its key is in the closed set', () {
      final o = _b(_outage());
      expect(visibleBanners([o], {o.key}), [o]);
    });
  });

  group('controller', () {
    late List<String> calls;
    late List<Map<String, dynamic>> events;
    late DateTime now;

    AgentController make() {
      final c = MockClient((req) async {
        calls.add('${req.method} ${req.url.path}');
        if (req.url.path.endsWith('/banner-event')) {
          events.add(jsonDecode(req.body) as Map<String, dynamic>);
          return http.Response('', 204);
        }
        return http.Response('[]', 200);
      });
      final ctrl = AgentController(
        bridgeClient: BridgeClient(baseUrl: 'http://test', httpClient: c, secretHeaders: () async => {}),
        sseClient: SseClient(baseUrl: 'http://test', httpClient: c),
        getPeerId: () async => 'p1',
        clock: () => now,
        bannerImages: BannerImageCache(dir: Directory.systemTemp.createTempSync('ypb'), fetch: (_) async => Uint8List(0)),
      );
      ctrl.peerId.value = 'p1';
      return ctrl;
    }

    setUp(() {
      calls = [];
      events = [];
      now = DateTime(2026, 12, 20, 10);
    });

    test('config sets the banners; closing a promo is remembered across restarts', () async {
      final ctrl = make();
      ctrl.applyConfig(PollConfig.fromJson({'banners': [_outage(), _promo()]}));
      expect(ctrl.shownBanners.map((b) => b.id), [1, 2]);
      await ctrl.closeBanner(ctrl.banners.firstWhere((b) => b.id == 1)); // outage: ignored
      await ctrl.closeBanner(ctrl.banners.firstWhere((b) => b.id == 2));
      expect(ctrl.shownBanners.map((b) => b.id), [1]);
      await Future.delayed(Duration.zero);

      final again = make();
      await again.loadPersistedState();
      expect(again.banners.map((b) => b.id), [1, 2], reason: 'last list kept until the bridge answers');
      expect(again.shownBanners.map((b) => b.id), [1]);
    });

    test('an empty list from the bridge removes the banners', () {
      final ctrl = make();
      ctrl.applyConfig(PollConfig.fromJson({'banners': [_outage()]}));
      ctrl.applyConfig(PollConfig.fromJson({'banners': []}));
      expect(ctrl.shownBanners, isEmpty);
    });

    test('one impression per banner per day; clicks every time; failures are silent', () async {
      final ctrl = make();
      final b = _b(_promo());
      await ctrl.bannerShown(b);
      await ctrl.bannerShown(b);
      expect(events, [{'banner_id': 2, 'event': 'impression'}]);
      now = now.add(const Duration(days: 1));
      await ctrl.bannerShown(b);
      expect(events.length, 2);
      await ctrl.bannerClicked(b);
      await ctrl.bannerClicked(b);
      expect(events.where((e) => e['event'] == 'click').length, 2);

      final broken = AgentController(
        bridgeClient: BridgeClient(baseUrl: 'http://test', httpClient: MockClient((_) async => throw 'offline'),
            secretHeaders: () async => {}),
        sseClient: SseClient(baseUrl: 'http://test', httpClient: MockClient((_) async => http.Response('', 500))),
        getPeerId: () async => 'p1',
      );
      await broken.bannerShown(_b(_outage(id: 9)));
      await broken.bannerClicked(_b(_outage(id: 9)));
    });
  });

  group('images', () {
    test('fetched once per edition through the bridge client and kept on disk', () async {
      final dir = Directory.systemTemp.createTempSync('ypb');
      var fetched = 0;
      final png = Uint8List.fromList([1, 2, 3]);
      Future<Uint8List> fetch(String path) async {
        expect(path, '/api/device/p1/banner/2/image');
        fetched++;
        return png;
      }

      final b = _b(_promo());
      expect(await BannerImageCache(dir: dir, fetch: fetch).load(b), png);
      expect(await BannerImageCache(dir: dir, fetch: fetch).load(b), png);
      expect(fetched, 1);
      final edited = _b(_promo(updated: '2026-12-22T00:00:00Z'));
      await BannerImageCache(dir: dir, fetch: fetch).load(edited);
      expect(fetched, 2);
      expect(dir.listSync().length, 1, reason: 'the old edition is removed');
    });

    test('the bridge client sends the agent secret and refuses absolute URLs', () async {
      Map<String, String>? headers;
      final client = BridgeClient(
        baseUrl: 'http://test',
        httpClient: MockClient((req) async {
          headers = req.headers;
          return http.Response.bytes([7, 7], 200);
        }),
        secretHeaders: () async => {'X-Agent-Secret': 's3cret'},
      );
      expect(await client.bannerImage('/api/x.png'), [7, 7]);
      expect(headers?['X-Agent-Secret'], 's3cret');
      expect(() => client.bannerImage('https://evil.example/x.png'), throwsA(isA<BridgeException>()));
      expect(() => client.bannerImage('//evil.example/x.png'), throwsA(isA<BridgeException>()));
    });
  });

  testWidgets('outage has no close button, promo has one; the link shows only for an allowed host', (t) async {
    final c = MockClient((req) async => http.Response('', 204));
    final ctrl = AgentController(
      bridgeClient: BridgeClient(baseUrl: 'http://test', httpClient: c, secretHeaders: () async => {}),
      sseClient: SseClient(baseUrl: 'http://test', httpClient: c),
      getPeerId: () async => 'p1',
      bannerImages: BannerImageCache(dir: Directory.systemTemp.createTempSync('ypb'), fetch: (_) async => Uint8List(0)),
    );
    ctrl.applyConfig(PollConfig.fromJson({'banners': [
      _outage(),
      {..._promo(link: 'https://yapomogu.com/sale'), 'image_url': null},
      {..._promo(id: 3, link: 'https://evil.example/'), 'image_url': null, 'title': 'Чужая'},
    ]}));
    await t.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: BannerList(ctrl: ctrl)))));
    await t.pump();
    expect(find.text('Не работает 1С'), findsOneWidget);
    expect(find.byIcon(Icons.warning_amber_rounded), findsOneWidget);
    expect(find.byTooltip('Скрыть'), findsNWidgets(2));
    expect(find.text('Подробнее'), findsOneWidget);

    await t.tap(find.byTooltip('Скрыть').first);
    await t.pump();
    await t.pump();
    expect(find.text('Новые ноутбуки'), findsNothing);
    expect(find.text('Не работает 1С'), findsOneWidget);
  });
}
