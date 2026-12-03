import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'plan_service.dart';

/// Apple in-app purchases for the iOS build.
///
/// Apple requires digital plans and top-ups bought in an iOS app to go through
/// in-app purchase (App Store Guideline 3.1.1), so on iOS the Subscribe screen
/// sells through StoreKit instead of Razorpay. The product ids in App Store
/// Connect are the `plan_catalogue` SKUs (pro_monthly, topup_boost, ...).
///
/// Nothing is granted on the device. Each purchase's signed transaction goes to
/// the `apple-iap-verify` edge function, which checks Apple's signature and
/// grants the plan or virtual cash; only then is the StoreKit transaction
/// finished. If that call fails, the transaction stays open and StoreKit hands
/// it back on the next launch, so a paid purchase is never lost.
///
/// [start] must run at launch: StoreKit delivers unfinished and renewed
/// transactions to whichever listener is attached, whether or not the
/// Subscribe screen is open.
class AppStoreIapService extends ChangeNotifier {
  AppStoreIapService._internal();
  static final AppStoreIapService instance = AppStoreIapService._internal();

  /// Every SKU that might be on sale in the App Store. Products not yet approved
  /// (or the ₹1 trial, which Apple has no price tier for) are simply not
  /// returned by StoreKit and are not shown.
  static const Set<String> productIds = {
    'pro_week',
    'pro_monthly',
    'pro_annual',
    'titan_monthly',
    'titan_annual',
    'topup_mini',
    'topup_boost',
    'topup_plus',
    'topup_max',
  };

  static bool get isSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  final InAppPurchase _iap = InAppPurchase.instance;
  StreamSubscription<List<PurchaseDetails>>? _sub;

  Map<String, ProductDetails> _products = {};
  bool _storeAvailable = false;
  bool _loading = false;
  String? _busySku;
  bool _restoring = false;

  /// StoreKit's products, keyed by SKU, with the local price string Apple
  /// will charge ("₹149.00"). Empty until [loadProducts] finishes.
  Map<String, ProductDetails> get products => _products;
  bool get storeAvailable => _storeAvailable;
  bool get loading => _loading;

  /// The SKU whose purchase sheet is open or being verified, if any.
  String? get busySku => _busySku;
  bool get restoring => _restoring;

  final StreamController<IapEvent> _events = StreamController.broadcast();

  /// One event per finished purchase, failure or restore, for the UI to show.
  Stream<IapEvent> get events => _events.stream;

  void start() {
    if (!isSupported || _sub != null) return;
    _sub = _iap.purchaseStream.listen(
      _onPurchases,
      onError: (Object e) => debugPrint('AppStoreIapService stream error: $e'),
    );
  }

  Future<void> loadProducts() async {
    if (!isSupported || _loading) return;
    _loading = true;
    notifyListeners();
    try {
      _storeAvailable = await _iap.isAvailable();
      if (_storeAvailable) {
        final res = await _iap.queryProductDetails(productIds);
        if (res.error != null) {
          debugPrint('AppStoreIapService: product query failed: ${res.error}');
        }
        if (res.notFoundIDs.isNotEmpty) {
          debugPrint('AppStoreIapService: not in the store yet: ${res.notFoundIDs}');
        }
        _products = {for (final p in res.productDetails) p.id: p};
      }
    } catch (e) {
      debugPrint('AppStoreIapService: could not load products: $e');
    } finally {
      _loading = false;
      notifyListeners();
    }
  }

  /// Opens Apple's purchase sheet for [sku]. The outcome arrives on [events].
  Future<void> buy(String sku, {required bool consumable}) async {
    final product = _products[sku];
    final user = Supabase.instance.client.auth.currentUser;
    if (product == null || user == null || _busySku != null) return;
    if (user.isAnonymous) {
      _events.add(const IapEvent.failed('Please create an account before purchasing.'));
      return;
    }

    _busySku = sku;
    notifyListeners();
    // The user id becomes the transaction's appAccountToken, which the server
    // checks so one account cannot redeem another's purchase.
    final param = PurchaseParam(productDetails: product, applicationUserName: user.id);
    try {
      final started = consumable
          ? await _iap.buyConsumable(purchaseParam: param)
          : await _iap.buyNonConsumable(purchaseParam: param);
      if (!started) _clearBusy();
    } catch (e) {
      // For example a purchase of the same product still being processed.
      debugPrint('AppStoreIapService: buy failed: $e');
      _clearBusy();
      _events.add(const IapEvent.failed('Could not start the purchase. Please try again.'));
    }
  }

  /// Asks StoreKit to send back every active subscription on this Apple ID.
  /// They arrive on the purchase stream as restored and are verified like
  /// purchases, against the signed-in account.
  Future<void> restore() async {
    final user = Supabase.instance.client.auth.currentUser;
    if (!isSupported || user == null || _restoring) return;
    _restoring = true;
    notifyListeners();
    try {
      await _iap.restorePurchases(applicationUserName: user.id);
    } catch (e) {
      debugPrint('AppStoreIapService: restore failed: $e');
      _events.add(const IapEvent.failed('Could not restore purchases. Please try again.'));
    } finally {
      // StoreKit sends nothing when there is nothing to restore, so this is
      // the only signal that the restore is over.
      _restoring = false;
      notifyListeners();
    }
  }

  Future<void> _onPurchases(List<PurchaseDetails> purchases) async {
    var restoredAny = false;
    for (final p in purchases) {
      switch (p.status) {
        case PurchaseStatus.pending:
          // Ask to Buy, or a payment needing approval. Apple sends it again
          // once it is decided.
          _events.add(IapEvent.pending(p.productID));
          break;
        case PurchaseStatus.canceled:
          await _finish(p);
          _clearBusy(p.productID);
          break;
        case PurchaseStatus.error:
          await _finish(p);
          _clearBusy(p.productID);
          _events.add(IapEvent.failed(p.error?.message ?? 'The purchase did not go through.'));
          break;
        case PurchaseStatus.purchased:
        case PurchaseStatus.restored:
          final granted = await _verify(p);
          if (granted) {
            await _finish(p);
            if (p.status == PurchaseStatus.restored) {
              restoredAny = true;
            } else {
              _events.add(IapEvent.purchased(p.productID));
            }
          } else if (p.status == PurchaseStatus.purchased) {
            _events.add(const IapEvent.failed(
                'Payment received, but we could not activate it yet. '
                'It will be applied automatically the next time you open the app.'));
          }
          _clearBusy(p.productID);
          break;
      }
    }
    if (restoredAny) {
      await _refreshAccount();
      _events.add(const IapEvent.restored());
    }
  }

  /// Sends the signed transaction to the server. True once it is granted, or
  /// refused for good (the server says retrying would never succeed), so the
  /// transaction can be finished.
  Future<bool> _verify(PurchaseDetails p) async {
    final signed = p.verificationData.serverVerificationData;
    if (signed.isEmpty) return false;
    try {
      final res = await Supabase.instance.client.functions.invoke(
        'apple-iap-verify',
        body: {'signedTransaction': signed},
      );
      if (p.status == PurchaseStatus.purchased) await _refreshAccount();
      return res.status == 200;
    } on FunctionException catch (e) {
      debugPrint('AppStoreIapService: verify failed (${e.status}): ${e.details}');
      return false;
    } catch (e) {
      debugPrint('AppStoreIapService: verify failed: $e');
      return false;
    }
  }

  Future<void> _finish(PurchaseDetails p) async {
    if (!p.pendingCompletePurchase) return;
    try {
      await _iap.completePurchase(p);
    } catch (e) {
      debugPrint('AppStoreIapService: completePurchase failed: $e');
    }
  }

  Future<void> _refreshAccount() async {
    await PlanService.instance.refresh();
  }

  void _clearBusy([String? sku]) {
    if (sku != null && _busySku != sku) return;
    _busySku = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _sub?.cancel();
    _events.close();
    super.dispose();
  }
}

enum IapEventKind { purchased, restored, pending, failed }

class IapEvent {
  final IapEventKind kind;
  final String? sku;
  final String? message;

  const IapEvent._(this.kind, {this.sku, this.message});
  const IapEvent.purchased(String sku) : this._(IapEventKind.purchased, sku: sku);
  const IapEvent.restored() : this._(IapEventKind.restored);
  const IapEvent.pending(String sku) : this._(IapEventKind.pending, sku: sku);
  const IapEvent.failed(String message) : this._(IapEventKind.failed, message: message);
}
