import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_hbb/yapomogu/icon_refresh.dart';

// After an update the desktop shortcut kept the RustDesk icon from Explorer's cache (build 103).

void main() {
  test('refreshes once per build', () async {
    SharedPreferences.setMockInitialValues({IconRefresh.prefKey: 103});
    var calls = 0;
    Future<void> refresh() async => calls++;

    expect(await IconRefresh.runOnce(103, refresh: refresh), isFalse);
    expect(await IconRefresh.runOnce(104, refresh: refresh), isTrue);
    expect(await IconRefresh.runOnce(104, refresh: refresh), isFalse);
    expect(calls, 1);
  });

  test('a fresh install refreshes too; dev builds never do', () async {
    SharedPreferences.setMockInitialValues({});
    var calls = 0;
    expect(await IconRefresh.runOnce(0, refresh: () async => calls++), isFalse);
    expect(await IconRefresh.runOnce(104, refresh: () async => calls++), isTrue);
    expect(calls, 1);
  });

  test('a failing refresh is not retried on every start', () async {
    SharedPreferences.setMockInitialValues({});
    expect(await IconRefresh.runOnce(104, refresh: () async => throw Exception('no ie4uinit')), isTrue);
    expect(await IconRefresh.runOnce(104, refresh: () async {}), isFalse);
  });
}
