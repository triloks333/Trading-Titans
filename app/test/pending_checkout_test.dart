// A Razorpay checkout whose result never reached the app.

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mobile/services/pending_checkout.dart';
import 'package:mobile/services/plan_service.dart';

const _key = 'pending_checkout_v1';

PaymentSession _session(String id) => PaymentSession(
  sku: 'topup_mini',
  kind: 'one_time',
  keyId: 'k',
  orderId: id,
  subscriptionId: null,
  isPrepaidOrder: false,
  title: 'Mini',
  currency: 'INR',
  amountPaise: 2900,
  prefillEmail: null,
  prefillName: null,
  prefillContact: null,
  hostedUrl: null,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  var paidShown = 0, unpaidShown = 0, lookups = 0;
  late Future<bool> Function() server;

  Future<bool> stored() async =>
      (await SharedPreferences.getInstance()).getString(_key) != null;

  /// Moves the stored checkout [by] into the past.
  Future<void> age(Duration by) async {
    final prefs = await SharedPreferences.getInstance();
    final at = DateTime.now().toUtc().subtract(by).toIso8601String();
    await prefs.setString(
      _key,
      prefs.getString(_key)!.replaceFirst(RegExp('"at":"[^"]+"'), '"at":"$at"'),
    );
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PendingCheckout.reset();
    paidShown = unpaidShown = lookups = 0;
    server = () async => false;
    PendingCheckout.lookup = (_) {
      lookups++;
      return server();
    };
    PendingCheckout.currentUserId = () => 'user-a';
    PendingCheckout.pollFor = const Duration(milliseconds: 40);
    PendingCheckout.pollEvery = const Duration(milliseconds: 5);
    PendingCheckout.onPaid = () async => paidShown++;
    PendingCheckout.onUnpaid = () => unpaidShown++;
  });

  test(
    'app restarted mid-payment: waits for the webhook, then confirms once',
    () async {
      await PendingCheckout.save(_session('o1'));
      PendingCheckout.reset(); // the restart
      server = () async => lookups >= 3;
      await PendingCheckout.recover();
      await PendingCheckout.recover();
      expect((paidShown, unpaidShown, await stored()), (1, 0, false));
    },
  );

  test('app restarted, not paid: says so once and keeps checking', () async {
    await PendingCheckout.save(_session('o1'));
    PendingCheckout.reset();
    await PendingCheckout.recover();
    await PendingCheckout.recover();
    expect((paidShown, unpaidShown, await stored()), (0, 1, true));
    server = () async => true;
    await PendingCheckout.recover();
    expect((paidShown, await stored()), (1, false));
  });

  test('a live checkout is left to its own listener', () async {
    await PendingCheckout.save(_session('o1'));
    server = () async => true;
    await PendingCheckout.recover();
    expect((lookups, paidShown), (0, 0));
    await PendingCheckout.complete();
    await PendingCheckout.recover();
    expect((lookups, paidShown, await stored()), (0, 0, false));
  });

  test(
    'reported as cancelled but paid: confirmed, even when resume races it',
    () async {
      await PendingCheckout.save(_session('o1'));
      server = () async => lookups >= 3;
      await Future.wait([PendingCheckout.failed(), PendingCheckout.recover()]);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect((paidShown, unpaidShown, await stored()), (1, 0, false));
    },
  );

  test('reported as cancelled and unpaid: no second message', () async {
    await PendingCheckout.save(_session('o1'));
    await PendingCheckout.failed();
    expect((paidShown, unpaidShown), (0, 0));
  });

  test('offline is not treated as unpaid, however old', () async {
    await PendingCheckout.save(_session('o1'));
    PendingCheckout.reset();
    server = () async => throw Exception('offline');
    await PendingCheckout.recover();
    await age(const Duration(hours: 5));
    await PendingCheckout.recover();
    expect((unpaidShown, await stored()), (0, true));
    server = () async => true;
    await PendingCheckout.recover();
    expect((paidShown, await stored()), (1, false));
  });

  test('old and unpaid: dropped quietly', () async {
    await PendingCheckout.save(_session('o1'));
    PendingCheckout.reset();
    await age(const Duration(minutes: 21));
    await PendingCheckout.recover();
    expect((lookups, unpaidShown, await stored()), (1, 0, false));
  });

  test('never checked while signed out or as another account', () async {
    await PendingCheckout.save(_session('o1'));
    PendingCheckout.reset();
    for (final who in [null, 'user-b']) {
      PendingCheckout.currentUserId = () => who;
      await PendingCheckout.recover();
    }
    expect((lookups, await stored()), (0, true));
  });
}
