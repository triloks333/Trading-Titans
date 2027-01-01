import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'churn_telemetry_service.dart';
import 'plan_service.dart';
import 'supabase_service.dart';

/// Remembers the Razorpay checkout that is open, so its result is not lost when
/// Android restarts the app while the user is in their UPI app.
///
/// Razorpay reports success or failure through listeners on the subscribe
/// screen. On low-memory phones Android often kills the app while GPay or
/// PhonePe is in front; the user then comes back to a fresh app, the listener
/// is gone, and the payment result never arrives. Razorpay can also report
/// "cancelled" for a UPI payment that did go through. The webhook still credits
/// the account in both cases, so [recover] asks the server what really happened.
/// It runs on every cold start and resume, and after a failed result.
class PendingCheckout {
  PendingCheckout._();

  static const _key = 'pending_checkout_v1';

  /// After this long, a checkout that is still unpaid counts as abandoned. UPI
  /// collect requests expire in about 10 minutes.
  static const abandonAfter = Duration(minutes: 20);

  /// How long [recover] waits for the webhook on a recent checkout.
  @visibleForTesting
  static Duration pollFor = const Duration(seconds: 30);
  @visibleForTesting
  static Duration pollEvery = const Duration(seconds: 3);

  /// Whether the server has credited a session. Throws when it cannot tell.
  @visibleForTesting
  static Future<bool> Function(PaymentSession) lookup = _serverLookup;
  @visibleForTesting
  static String? Function() currentUserId = _signedInUserId;

  /// Refreshes the account and tells the user the payment arrived. Set by main.
  static Future<void> Function()? onPaid;

  /// Tells the user a cut-off checkout has not been paid. Set by main.
  static void Function()? onUnpaid;

  static Future<bool> _serverLookup(PaymentSession s) => SupabaseService().isPaymentGranted(s);
  static String? _signedInUserId() => SupabaseService().currentUser?.id;

  /// The checkout whose Razorpay listener is alive in this process. It will
  /// report its own result, so [recover] leaves it alone.
  static String? _liveId;

  /// The last checkout reported as successful, so it is never reported twice.
  static String? _doneId;
  static bool _recovering = false;

  /// [recover] was called while it was already running. Closing Razorpay reports
  /// a failure and resumes the app at the same moment, so this is the usual case.
  static bool _again = false;

  @visibleForTesting
  static void reset() {
    _liveId = null;
    _doneId = null;
    _recovering = false;
    _again = false;
  }

  /// Called just before the payment opens. [live] is false for the browser
  /// checkout, which has no listener.
  static Future<void> save(PaymentSession session, {bool live = true}) async {
    final id = session.orderId ?? session.subscriptionId;
    if (id == null || id.isEmpty) return;
    _liveId = live ? id : null;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _key,
        jsonEncode({
          'sku': session.sku,
          'kind': session.kind,
          'order_id': session.orderId,
          'subscription_id': session.subscriptionId,
          'user_id': currentUserId(),
          'at': DateTime.now().toUtc().toIso8601String(),
        }),
      );
    } catch (_) {}
  }

  /// Called when Razorpay reports success through its listener.
  static Future<void> complete() async {
    _doneId = _liveId;
    _liveId = null;
    try {
      await (await SharedPreferences.getInstance()).remove(_key);
    } catch (_) {}
  }

  /// Called when Razorpay reports a failure. The payment may still have gone
  /// through, so the checkout is kept and checked with the server.
  static Future<void> failed() async {
    _liveId = null;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw == null) return;
      await prefs.setString(_key, jsonEncode({...jsonDecode(raw) as Map<String, dynamic>, 'told': true}));
    } catch (_) {}
    await recover();
  }

  /// Called when the screen holding the listener goes away.
  static void release() => _liveId = null;

  /// Checks a checkout whose result never arrived. Never throws.
  static Future<void> recover() async {
    if (_recovering) {
      _again = true;
      return;
    }
    _recovering = true;
    try {
      do {
        _again = false;
        await _recover();
      } while (_again);
    } catch (_) {
      // Best effort; the webhook has already credited any real payment.
    } finally {
      _recovering = false;
    }
  }

  static Future<void> _recover() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return;
    final m = jsonDecode(raw) as Map<String, dynamic>;
    final orderId = m['order_id'] as String?;
    final subId = m['subscription_id'] as String?;
    final id = orderId ?? subId;
    final at = DateTime.tryParse('${m['at']}');
    if (id == null || at == null) {
      await prefs.remove(_key);
      return;
    }
    final old = DateTime.now().difference(at) > abandonAfter;

    // Another account's checkout is invisible to this one, so "unpaid" would be
    // a guess. Signed out: wait for the sign-in.
    final me = currentUserId();
    if (me == null) return;
    if (m['user_id'] != null && m['user_id'] != me) {
      if (old) await prefs.remove(_key);
      return;
    }

    // True once the listener has the result, or a newer checkout replaced this.
    bool superseded() => id == _doneId || (id == _liveId && !old) || prefs.getString(_key) != raw;
    if (superseded()) return;

    final sku = m['sku'] as String?;
    final session = PaymentSession(
      sku: sku ?? '',
      kind: (m['kind'] as String?) ?? 'one_time',
      keyId: '',
      orderId: orderId,
      subscriptionId: subId,
      isPrepaidOrder: false,
      title: '',
      currency: 'INR',
      amountPaise: 0,
      prefillEmail: null,
      prefillName: null,
      prefillContact: null,
      hostedUrl: null,
    );

    final deadline = DateTime.now().add(old ? Duration.zero : pollFor);
    var paid = false;
    var answered = false;
    while (true) {
      try {
        paid = await lookup(session);
        answered = true;
      } catch (_) {
        answered = false;
      }
      if (superseded()) return;
      if (paid || !DateTime.now().isBefore(deadline)) break;
      await Future<void>.delayed(pollEvery);
      if (superseded()) return;
    }

    if (paid) {
      _doneId = id;
      await prefs.remove(_key);
      ChurnTelemetryService.instance.recordPaywallStep('purchase_success', sku: sku, code: 'recovered');
      await onPaid?.call();
      return;
    }
    // Offline is not "unpaid". Ask again on the next resume.
    if (!answered) return;

    final told = m['told'] == true;
    if (old) {
      await prefs.remove(_key);
      // A reported failure is already in the funnel as purchase_failed.
      if (!told || m['cut_off'] == true) ChurnTelemetryService.instance.recordPaywallStep('checkout_abandoned', sku: sku);
    } else if (!told) {
      await prefs.setString(_key, jsonEncode({...m, 'told': true, 'cut_off': true}));
      onUnpaid?.call();
    }
  }
}
