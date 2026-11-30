import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'auth_service.dart';
import 'churn_telemetry_service.dart';
import 'plan_service.dart';
import 'supabase_service.dart';

/// Remembers the Razorpay checkout that is open, so its result is not lost when
/// Android restarts the app while the user is in their UPI app.
///
/// Razorpay reports success or failure through listeners on the subscribe
/// screen. On low-memory phones Android often kills the app while GPay or
/// PhonePe is in front; the user then comes back to a fresh app, the listener
/// is gone, and the payment result never arrives. The webhook still credits the
/// account, but the user sees no confirmation and the paywall funnel records no
/// purchase. [recover] runs on every cold start and resume and closes that gap.
class PendingCheckout {
  PendingCheckout._();

  static const _key = 'pending_checkout_v1';

  /// After this long without a result, a checkout that is still unpaid counts
  /// as abandoned. UPI collect requests expire in about 10 minutes.
  static const abandonAfter = Duration(minutes: 20);

  /// Set by [clear] at once, so a result arriving through the normal listener
  /// is never counted a second time by a [recover] already in flight.
  static String? _handledOrderId;
  static bool _recovering = false;

  /// Called just before Razorpay opens.
  static Future<void> save(PaymentSession session) async {
    final id = session.orderId ?? session.subscriptionId;
    if (id == null || id.isEmpty) return;
    _handledOrderId = null;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _key,
        jsonEncode({
          'sku': session.sku,
          'kind': session.kind,
          'order_id': session.orderId,
          'subscription_id': session.subscriptionId,
          'at': DateTime.now().toUtc().toIso8601String(),
        }),
      );
    } catch (_) {}
  }

  /// Called as soon as Razorpay reports a result through its listener.
  static Future<void> clear() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw != null) {
        final m = jsonDecode(raw) as Map<String, dynamic>;
        _handledOrderId = (m['order_id'] ?? m['subscription_id']) as String?;
      }
      await prefs.remove(_key);
    } catch (_) {}
  }

  /// Checks a checkout left open by a previous run. Never throws.
  static Future<void> recover() async {
    if (_recovering) return;
    _recovering = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw == null) return;
      final m = jsonDecode(raw) as Map<String, dynamic>;
      final orderId = m['order_id'] as String?;
      final subId = m['subscription_id'] as String?;
      final id = orderId ?? subId;
      if (id == null || id == _handledOrderId) return;
      final sku = m['sku'] as String?;
      final at = DateTime.tryParse('${m['at']}') ?? DateTime.now();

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
      final paid = await SupabaseService().waitForPaymentGrant(session, timeout: const Duration(seconds: 4));
      // The listener may have delivered the result while we were checking.
      if (id == _handledOrderId || prefs.getString(_key) != raw) return;

      if (paid) {
        await prefs.remove(_key);
        ChurnTelemetryService.instance.recordPaywallStep('purchase_success', sku: sku, code: 'recovered');
        await PlanService.instance.refresh();
        final ctx = AuthService.navigatorKey.currentContext;
        if (ctx != null && ctx.mounted) {
          await ctx.read<AuthService>().refreshUser();
        }
        final ctx2 = AuthService.navigatorKey.currentContext;
        if (ctx2 != null && ctx2.mounted) {
          ScaffoldMessenger.maybeOf(ctx2)?.showSnackBar(const SnackBar(
            content: Text('Payment confirmed. Your purchase has been added to your account.'),
            duration: Duration(seconds: 6),
            behavior: SnackBarBehavior.floating,
          ));
        }
        return;
      }

      if (DateTime.now().difference(at) > abandonAfter) {
        await prefs.remove(_key);
        ChurnTelemetryService.instance.recordPaywallStep('checkout_abandoned', sku: sku);
      }
    } catch (_) {
      // Best effort; the webhook has already credited any real payment.
    } finally {
      _recovering = false;
    }
  }
}
