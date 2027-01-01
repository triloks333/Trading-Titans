// The admin Intelligence tab froze the whole app for about 10 seconds at a time
// until Android closed it (Sentry TRADING-TITANS-E). Every live event redrew the
// tab, and each redraw copied every user's metrics again for every button.

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/screens/main/admin_customer_intelligence_screen.dart';

const _users = 458, _buttons = 154; // Production on 30 Dec 2026.

Map<String, dynamic> _row(int u, Map<String, dynamic> metrics) =>
    {'user_id': 'user-$u', 'metrics': metrics, 'updated_at': '2026-12-30T10:00:00Z'};

void main() {
  test('totals, users and averages come from every user', () {
    final s = AdminIntelStore();
    addTearDown(s.dispose);
    s.putState(_row(1, {'btn_buy_clicks_30d': 4, 'btn_buy_rage_double_taps': 0}));
    s.putState(_row(2, {'btn_buy_clicks_30d': '2', 'btn_sell_clicks_30d': 1}));
    expect(s.sum('btn_buy_clicks_30d'), 6);
    expect(s.usersWith('btn_buy_clicks_30d'), 2);
    expect(s.usersWith('btn_buy_rage_double_taps'), 0);
    expect(s.avgOfUsers('btn_buy_clicks_30d'), 3);
    expect(s.sum('missing'), 0);
    expect(s.avgOfUsers('missing'), 0);
    expect(s.entities('btn_', '_clicks_30d'), {'buy', 'sell'});
    expect(problemButtonCount(s), 0);
  });

  test('a new upload from a user replaces their old numbers', () {
    final s = AdminIntelStore();
    addTearDown(s.dispose);
    s.putState(_row(1, {'btn_buy_rage_double_taps': 3}));
    expect(problemButtonCount(s), 1);
    s.putState(_row(1, {'btn_buy_clicks_30d': 5}));
    expect(s.sum('btn_buy_rage_double_taps'), 0);
    expect(s.sum('btn_buy_clicks_30d'), 5);
    expect(problemButtonCount(s), 0);
  });

  testWidgets('a burst of live events redraws the tab once, not once each', (tester) async {
    final s = AdminIntelStore();
    var redraws = 0;
    s.addListener(() => redraws++);
    for (var i = 0; i < 300; i++) {
      s.addEvent({'id': i, 'name': 'tap', 'created_at': '2026-12-30T10:00:00Z'});
    }
    await tester.pump(AdminIntelStore.redrawEvery);
    expect(redraws, 1);
    expect(s.events.length, 300);
    // Later events still show up.
    s.addEvent({'id': 300, 'name': 'tap', 'created_at': '2026-12-30T10:00:01Z'});
    await tester.pump(AdminIntelStore.redrawEvery);
    expect(redraws, 2);
    s.dispose();
    s.setNames({'a': 'b'}); // A load that finishes after the screen closed.
  });

  test('one redraw at the real number of users and buttons is quick', () {
    final s = AdminIntelStore();
    addTearDown(s.dispose);
    for (var u = 0; u < _users; u++) {
      s.putState(_row(u, {
        for (var b = 0; b < _buttons; b++) ...{'btn_b${b}_clicks_30d': 2, 'btn_b${b}_clicks_7d': 1},
      }));
    }
    final t = Stopwatch()..start();
    expect(problemButtonCount(s), 0);
    // Generous for a slow test machine; the old code took over 4 seconds.
    expect(t.elapsedMilliseconds, lessThan(1500));
  });
}
