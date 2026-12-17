import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:in_app_purchase_android/in_app_purchase_android.dart';
import 'package:chatcore/chat-core.dart';
import 'package:ox_common/analytics/analytics.dart';
import 'package:ox_common/log_util.dart';
import 'package:ox_common/login/login_manager.dart';
import 'package:ox_common/purchase/purchase_idempotency_manager.dart';
import 'package:ox_common/purchase/purchase_intent.dart';
import 'package:ox_common/purchase/subscription_product_prices.dart';
import 'package:ox_common/purchase/subscription_trials.dart';
import 'package:ox_common/purchase/subscription_platform.dart';
import 'package:ox_common/purchase/subscription_registry.dart';
import 'package:ox_common/purchase/purchase_service.dart';
import 'package:ox_common/purchase/purchase_stats.dart';
import 'package:ox_common/store_shots/store_shots_flag.dart';

/// Purchase result returned from purchaseProduct/restorePurchases
class PurchaseResult {
  PurchaseResult({
    required this.success,
    this.errorMessage,
    this.verificationResult,
    this.purchaseDetails,
    this.isCanceled = false,
    this.isAlreadyRestored = false,
    this.isSubscriptionExpired = false,
    this.errorCode,
    this.step,
    this.detail,
  });

  /// Whether the purchase was successful (new delivery completed)
  final bool success;

  /// Error message if purchase failed
  final String? errorMessage;

  /// The store's own error code when it reported one (Play's billing
  /// response code), for usage stats; never shown.
  final String? errorCode;

  /// Where a failed purchase stopped, for usage stats; never shown.
  final PurchaseStep? step;

  /// A fixed word that narrows [step] down (a BillingResponse name, why the
  /// relay check failed, an exception class); never message text.
  final String? detail;

  /// Payment verification result (available on success)
  final PaymentVerificationResult? verificationResult;

  /// Purchase details (available on success)
  final PurchaseDetails? purchaseDetails;

  /// Whether the purchase was canceled by user
  final bool isCanceled;

  /// Restore only: entitlement already present (circle exists), no new delivery. Not error.
  final bool isAlreadyRestored;

  /// Subscription in receipt is expired; transaction was finished. UI should prompt "Tap to renew".
  final bool isSubscriptionExpired;

  /// Create success result
  factory PurchaseResult.success({
    required PaymentVerificationResult verificationResult,
    required PurchaseDetails purchaseDetails,
  }) {
    return PurchaseResult(
      success: true,
      verificationResult: verificationResult,
      purchaseDetails: purchaseDetails,
      isCanceled: false,
    );
  }

  /// Create error result
  factory PurchaseResult.error(
    String errorMessage, {
    String? code,
    PurchaseStep? step,
    String? detail,
  }) {
    return PurchaseResult(
      success: false,
      errorMessage: errorMessage,
      isCanceled: false,
      errorCode: code,
      step: step,
      detail: detail,
    );
  }

  /// Create canceled result.
  /// [message] Optional platform message (e.g. iOS "This transaction has been cancelled by the user.").
  /// UI should show [message] if present, otherwise localized fallback.
  factory PurchaseResult.canceled({String? message}) {
    return PurchaseResult(
      success: false,
      errorMessage: message,
      isCanceled: true,
    );
  }

  /// Restore only: circle already exists, nothing new to restore. Not success, not error.
  factory PurchaseResult.alreadyRestored() {
    return PurchaseResult(
      success: false,
      errorMessage: null,
      isCanceled: false,
      isAlreadyRestored: true,
    );
  }

  /// Subscription in receipt is expired; transaction finished so user can renew. Not success, not error.
  factory PurchaseResult.subscriptionExpired({String? message}) {
    return PurchaseResult(
      success: false,
      errorMessage: message ?? 'Subscription has expired. Please renew your subscription.',
      isCanceled: false,
      isSubscriptionExpired: true,
    );
  }
}

/// Thrown into a purchase or restore that was still waiting when its session
/// ended (another one replaced it, the user left checkout, the app shut it
/// down).
class PurchaseSessionEnded implements Exception {
  PurchaseSessionEnded(this.cause, this.reason);

  /// A fixed word for usage stats, e.g. `replaced_by_purchase`.
  final String cause;

  /// The log line's wording.
  final String reason;

  @override
  String toString() => 'Purchase session ended: $reason';
}

/// A purchase Play finished while nobody in the app was waiting for it, now
/// confirmed with the relay and its circle joined (see
/// [PurchaseManager.recovered]).
class RecoveredPurchase {
  const RecoveredPurchase({required this.productId, this.verificationResult});

  /// Logical product id (loc1.level2.yearly).
  final String productId;
  final PaymentVerificationResult? verificationResult;
}

enum _SessionType { purchase, restore }

/// Internal session used to route purchaseStream events and complete Futures.
class _PurchaseSession {
  _PurchaseSession({
    required this.type,
    required this.productIds,
    required this.createdAt,
    required this.window,
    required this.idleTimeout,
    this.completer,
    this.restoreCompleters,
  });

  final _SessionType type;

  /// Allowed products for routing. For restore this is usually empty (allow all).
  final Set<String> productIds;

  /// When the session starts (used by time window filter).
  final DateTime createdAt;

  /// Accept events whose transactionDate is within [createdAt - window, now + window].
  final Duration window;

  /// Restore session ends when no new events arrive for [idleTimeout].
  final Duration idleTimeout;

  /// Completer for purchase session (single product)
  final Completer<PurchaseResult>? completer;

  /// Completers for restore session (multiple products)
  final Map<String, Completer<PurchaseResult>>? restoreCompleters;

  Timer? _idleTimer;

  void touch(VoidCallback onIdle) {
    _idleTimer?.cancel();
    _idleTimer = Timer(idleTimeout, onIdle);
  }

  void dispose() {
    _idleTimer?.cancel();
    _idleTimer = null;
  }
}

/// Global purchase manager that listens to purchaseStream at app startup,
/// but only processes events when a session (purchase/restore) is active.
///
/// Design goals:
/// - Global listener always on (never resubscribe) to avoid missing events.
/// - No silent restore / no startup processing (per your policy).
/// - Session-based routing with strict filters to avoid old restored events polluting new purchases.
/// - Local txKey de-duplication to prevent duplicated processing & log flood.
/// - Restore session ends by idle-timeout and auto-unregisters.
class PurchaseManager {
  static final PurchaseManager instance = PurchaseManager._();

  final InAppPurchase _inAppPurchase = InAppPurchase.instance;
  StreamSubscription<List<PurchaseDetails>>? _subscription;
  bool _isInitialized = false;

  /// Debouncing map to prevent duplicate purchases
  final Map<String, bool> _pendingPurchases = {};

  /// True while a purchase the user just made in this app is being verified
  /// with the relay: Play has taken it, the circle is being set up. Leaving
  /// the checkout page then must not report it as canceled (two real trials,
  /// 2026-11-27 and 12-01, were shown as canceled that way after a back press
  /// within a second of Play's sheet closing); pages block going back meanwhile.
  final ValueNotifier<bool> verifying = ValueNotifier<bool>(false);
  int _verifyRun = 0;

  /// Active routing session (purchase or restore)
  _PurchaseSession? _activeSession;

  /// Local dedupe: txKey -> lastSeenAt
  final Map<String, DateTime> _seenTxKeys = {};

  /// Dedupe retention (prevents log flood & repeated processing)
  final Duration _seenRetention = const Duration(minutes: 10);

  /// Purchases Play finished with nobody waiting, recovered: a page that
  /// sells circles can carry on as if its own purchase had gone through.
  Stream<RecoveredPurchase> get recovered => _recovered.stream;
  final _recovered = StreamController<RecoveredPurchase>.broadcast();

  /// Purchase token → when its recovery was last tried (failures wait
  /// [_recoveryRetry] before the next try).
  final Map<String, DateTime> _recoveryTried = {};
  static const _recoveryRetry = Duration(minutes: 10);
  DateTime? _lastUnfinishedQuery;
  AppLifecycleListener? _lifecycle;

  /// Overrides for tests: whether unfinished purchases are recovered (Android
  /// only otherwise), how Play is asked for them, and what recovering one does.
  @visibleForTesting
  static bool? debugRecoversUnfinished;
  @visibleForTesting
  static Future<List<PurchaseDetails>> Function()? debugQueryUnfinished;
  @visibleForTesting
  static Future<PurchaseProcessResponse?> Function(PurchaseDetails)? debugRecoverOne;
  /// Overrides for tests whether this phone started buying a purchase and
  /// never finished it (see [_startedHereNotFinished]).
  @visibleForTesting
  static Future<bool> Function(PurchaseDetails)? debugStartedHereNotFinished;

  PurchaseManager._();

  /// Initialize the purchase manager and subscribe to purchase stream.
  /// Call early in app init.
  Future<void> initialize() async {
    // Screenshot builds never talk to Play Billing.
    if (kStoreShots) return;
    if (_isInitialized) {
      LogUtil.d(() => 'PurchaseManager already initialized');
      return;
    }

    try {
      _subscription = _inAppPurchase.purchaseStream.listen(
        _handlePurchaseUpdates,
        onError: (error) {
          LogUtil.e(() => 'Purchase stream error: $error');
        },
        cancelOnError: false,
      );

      _isInitialized = true;
      LogUtil.d(() => 'PurchaseManager initialized successfully');

      // Back from a wallet app or Play: a purchase it finished meanwhile may
      // not have reached us (the app can be killed while away).
      _lifecycle ??= AppLifecycleListener(
        onResume: () => recoverUnfinishedPurchases(source: 'resume'),
      );

      // Preload subscription product prices so flow pages show price immediately (no loading).
      _preloadProductDetails();
    } catch (e) {
      LogUtil.e(() => 'Error initializing PurchaseManager: $e');
      rethrow;
    }
  }

  /// Preload all subscription product prices into [SubscriptionProductPrices]. Awaited so data is ready before user enters purchase flow.
  Future<void> _preloadProductDetails() async {
    try {
      final available = await _inAppPurchase.isAvailable();
      if (!available) {
        SubscriptionProductPrices.instance.updateFromMap({});
        return;
      }
      final productIds = SubscriptionPlatform.instance.productIdsForQuery;
      if (productIds.isEmpty) {
        SubscriptionProductPrices.instance.updateFromMap({});
        return;
      }
      final response = await _inAppPurchase.queryProductDetails(productIds);
      if (response.error != null) {
        LogUtil.w(() => '[PurchaseManager] Preload product details error: ${response.error}');
        SubscriptionProductPrices.instance.updateFromMap({});
        return;
      }
      final idToPriceMap = <String, String>{};
      final idToRawPriceMap = <String, double>{};
      await _fillProductPricesFromResponse(
        response.productDetails,
        idToPriceMap,
        idToRawPriceMap,
      );
      SubscriptionProductPrices.instance.updateFromMap(idToPriceMap, idToRawPriceMap);
      LogUtil.d(() => '[PurchaseManager] Preloaded ${idToPriceMap.length} product prices');
    } catch (e) {
      LogUtil.w(() => '[PurchaseManager] Preload product details failed: $e');
      SubscriptionProductPrices.instance.updateFromMap({});
    }
  }

  /// Fills idToPrice/idToRawPrice from store response.
  /// On iOS each detail has logical id (e.g. loc1.level1.monthly); one-to-one mapping.
  /// On Android product+plan: store returns 2 details per product (same id), we group by id
  /// and assign by rawPrice: lower → .monthly, higher → .yearly.
  static Future<void> _fillProductPricesFromResponse(
    List<ProductDetails> details,
    Map<String, String> idToPrice,
    Map<String, double> idToRawPrice,
  ) async {
    final hasLogicalIds = details.any((d) =>
        d.id.endsWith('.monthly') || d.id.endsWith('.yearly'));
    if (hasLogicalIds) {
      for (final d in details) {
        _addDetailToLogicalPriceMaps(d.id, d.price, d.rawPrice, idToPrice, idToRawPrice);
      }
      return;
    }
    // Android: duplicate ids (one per base plan). Prefer base plan id to assign monthly/yearly; fallback to rawPrice order.
    final byId = <String, List<ProductDetails>>{};
    for (final d in details) {
      byId.putIfAbsent(d.id, () => []).add(d);
    }
    for (final entry in byId.entries) {
      final id = entry.key;
      // The trial base plans only exist to carry the free-trial offer; they
      // never set the price shown.
      final list = entry.value.where((d) => !_trialBasePlanIds.contains(_getAndroidBasePlanId(d))).toList();
      int? trialDays;
      for (final d in entry.value) {
        if (_getAndroidBasePlanId(d) == _trialBasePlanId) trialDays ??= _freeTrialDays(d);
      }
      SubscriptionTrials.instance.set('$id.monthly', trialDays);
      SubscriptionTrials.instance.set('$id.yearly', null);
      if (list.isEmpty) continue;
      ProductDetails? monthlyDetail;
      ProductDetails? yearlyDetail;
      for (final d in list) {
        final planId = _getAndroidBasePlanId(d);
        if (planId == 'monthly') monthlyDetail = d;
        if (planId == 'yearly') yearlyDetail = d;
      }
      if (monthlyDetail == null || yearlyDetail == null) {
        list.sort((a, b) => a.rawPrice.compareTo(b.rawPrice));
        monthlyDetail ??= list.first;
        yearlyDetail ??= list.length >= 2 ? list[1] : list.first;
      }
      idToPrice['$id.monthly'] = monthlyDetail.price;
      idToRawPrice['$id.monthly'] = monthlyDetail.rawPrice;
      idToPrice['$id.yearly'] = yearlyDetail.price;
      idToRawPrice['$id.yearly'] = yearlyDetail.rawPrice;
    }
  }

  static void _addDetailToLogicalPriceMaps(
    String id,
    String price,
    double rawPrice,
    Map<String, String> idToPrice,
    Map<String, double> idToRawPrice,
  ) {
    if (id.endsWith('.monthly') || id.endsWith('.yearly')) {
      idToPrice[id] = price;
      idToRawPrice[id] = rawPrice;
    } else {
      idToPrice['$id.monthly'] = price;
      idToPrice['$id.yearly'] = price;
      idToRawPrice['$id.monthly'] = rawPrice;
      idToRawPrice['$id.yearly'] = rawPrice;
    }
  }

  /// Refreshes price for [productId] from store and updates [SubscriptionProductPrices] (with rawPrice for lowest-price logic).
  Future<void> refreshPrice(String productId) async {
    final d = await getProductDetails(productId);
    if (d != null) {
      SubscriptionProductPrices.instance.setPrice(productId, d.price, d.rawPrice);
    }
  }

  /// Picks the [ProductDetails] to pass to buy (so confirmation dialog shows correct plan/price).
  /// Prefer store base plan id (Android) to match monthly/yearly; fallback to rawPrice order if unavailable.
  static ProductDetails _productDetailsForPurchase(
    List<ProductDetails> details,
    String productId, {
    bool useTrial = false,
  }) {
    if (details.length == 1) return details.first;
    final wantYearly = productId.endsWith('.yearly');
    // The free-trial offer, only when the paywall showed it and Play still
    // offers it (it returns the offer only to eligible accounts). Its offer
    // token is what makes Play start the trial.
    if (!wantYearly && useTrial) {
      for (final d in details) {
        if (_getAndroidBasePlanId(d) == _trialBasePlanId && _freeTrialDays(d) != null) return d;
      }
    }
    final candidates = details.where((d) => !_trialBasePlanIds.contains(_getAndroidBasePlanId(d))).toList();
    final wantPlanId = wantYearly ? 'yearly' : 'monthly';
    for (final d in candidates) {
      final planId = _getAndroidBasePlanId(d);
      if (planId == wantPlanId) return d;
    }
    final sorted = (candidates.isEmpty ? List<ProductDetails>.from(details) : candidates)
      ..sort((a, b) => a.rawPrice.compareTo(b.rawPrice));
    return wantYearly ? sorted.last : sorted.first;
  }

  @visibleForTesting
  static Future<void> debugFillPrices(
    List<ProductDetails> details,
    Map<String, String> idToPrice,
    Map<String, double> idToRawPrice,
  ) =>
      _fillProductPricesFromResponse(details, idToPrice, idToRawPrice);

  @visibleForTesting
  static ProductDetails debugPickForPurchase(List<ProductDetails> details, String productId, {bool useTrial = false}) =>
      _productDetailsForPurchase(details, productId, useTrial: useTrial);

  /// Play base plan whose free-trial offer this build starts: the trial ends
  /// in a monthly charge (tool/play/create_trial.py --base monthly). Since
  /// 2026-12 it replaces `yearly-trial`: in the countries where most trials
  /// start, a whole year's price at the end of the trial was declined.
  static const _trialBasePlanId = 'monthly-trial';

  /// Copies of `monthly`/`yearly` that exist only to carry a trial offer.
  /// They never set the price shown and are never bought without the trial.
  /// `yearly-trial` stays for builds 53–61, which start the trial there;
  /// older builds match `monthly`/`yearly` exactly and see neither.
  static const _trialBasePlanIds = {'yearly-trial', 'monthly-trial'};

  /// Length in days of [d]'s free first phase, when [d] is a trial offer.
  static int? _freeTrialDays(ProductDetails d) {
    if (d is! GooglePlayProductDetails) return null;
    final idx = d.subscriptionIndex;
    final offers = d.productDetails.subscriptionOfferDetails;
    if (idx == null || offers == null || idx < 0 || idx >= offers.length) return null;
    final offer = offers[idx];
    if (offer.offerId == null || offer.pricingPhases.isEmpty) return null;
    final first = offer.pricingPhases.first;
    if (first.priceAmountMicros != 0) return null;
    final m = RegExp(r'^P(\d+)([DWM])$').firstMatch(first.billingPeriod);
    if (m == null) return null;
    final n = int.parse(m.group(1)!);
    return switch (m.group(2)) { 'W' => n * 7, 'M' => n * 30, _ => n };
  }

  /// Android: base plan id from [ProductDetails] when it is [GooglePlayProductDetails]. Null on iOS or when unavailable.
  static String? _getAndroidBasePlanId(ProductDetails d) {
    if (d is! GooglePlayProductDetails) return null;
    final idx = d.subscriptionIndex;
    final offers = d.productDetails.subscriptionOfferDetails;
    if (idx == null || offers == null || idx < 0 || idx >= offers.length) return null;
    return offers[idx].basePlanId;
  }

  /// Why the last [refreshPrices] got no prices, as a fixed word for usage
  /// stats: `unavailable` (Play billing isn't usable on this phone), Play's
  /// error code (`serviceUnavailable`…), `empty` (Play answered with none of
  /// the products: not sold to this account or country) or the exception's
  /// type. Null when it got prices.
  String? get lastPricesError => _lastPricesError;
  String? _lastPricesError;

  /// Refreshes prices for [productIds] in one query and updates notifiers.
  /// Uses store response list so Android's 2 details per product (monthly/yearly) are both applied.
  Future<void> refreshPrices(Set<String> productIds) async {
    if (productIds.isEmpty) return;
    try {
      final available = await _inAppPurchase.isAvailable();
      if (!available) {
        _lastPricesError = 'unavailable';
        return;
      }
      final idsToQuery = productIds
          .map((id) =>
              SubscriptionPlatform.instance.storeProductIdForQuery(id) ?? id)
          .toSet();
      final response = await _inAppPurchase.queryProductDetails(idsToQuery);
      if (response.error != null) {
        _lastPricesError = purchaseStatWord(response.error!.code) ?? 'query_error';
        return;
      }
      final idToPrice = <String, String>{};
      final idToRawPrice = <String, double>{};
      await _fillProductPricesFromResponse(
          response.productDetails, idToPrice, idToRawPrice);
      _lastPricesError = idToPrice.isEmpty ? 'empty' : null;
      SubscriptionProductPrices.instance.updateFromMap(idToPrice, idToRawPrice);
    } catch (e) {
      _lastPricesError = purchaseStatWord(e.runtimeType.toString()) ?? 'exception';
    }
  }

  /// Refreshes all subscription product prices. Call from page initState for silent refresh (updates all notifiers).
  /// On Android uses 6 store product IDs; prices are then mapped to 12 logical IDs in _fillProductPricesFromResponse.
  Future<void> refreshAllPrices() async {
    final productIds = SubscriptionPlatform.instance.productIdsForQuery;
    await refreshPrices(productIds);
  }

  /// Returns the lowest price (display string) if all products have a price; null if any product price is missing.
  String? getLowestPrice() => SubscriptionProductPrices.instance.getLowestPrice();

  /// --- Session APIs ---------------------------------------------------------

  /// Start a "new purchase" session. Must be called just before buyNonConsumable.
  ///
  /// Filters:
  /// - productId must match
  /// - ignores restored events entirely
  /// - only accepts transactionDate within a time window (default 2 minutes)
  void _beginPurchaseSession({
    required String productId,
    required Completer<PurchaseResult> completer,
    Duration acceptWindow = const Duration(minutes: 2),
  }) {
    _endSessionInternal(reason: 'beginPurchaseSession replaces old session', cause: 'replaced_by_purchase');

    _activeSession = _PurchaseSession(
      type: _SessionType.purchase,
      productIds: {productId},
      createdAt: DateTime.now(),
      window: acceptWindow,
      idleTimeout: const Duration(seconds: 0), // not used for purchase
      completer: completer,
    );

    LogUtil.d(() => '''
      [PurchaseManager] beginPurchaseSession:
      - productId: $productId
      - createdAt: ${_activeSession!.createdAt.toIso8601String()}
      - window: ${_activeSession!.window}
    ''');
  }

  /// Start a "restore purchases" session and call Store restore.
  ///
  /// Restore session ends automatically when no new events arrive for [idleTimeout].
  _PurchaseSession _beginRestoreSession({
    required Map<String, Completer<PurchaseResult>> restoreCompleters,
    Duration acceptWindow = const Duration(days: 3650), // accept almost all
    Duration idleTimeout = const Duration(seconds: 2),
  }) {
    _endSessionInternal(reason: 'beginRestoreSession replaces old session', cause: 'replaced_by_restore');

    _activeSession = _PurchaseSession(
      type: _SessionType.restore,
      productIds: <String>{}, // allow all (you can restrict if needed)
      createdAt: DateTime.now(),
      window: acceptWindow,
      idleTimeout: idleTimeout,
      restoreCompleters: restoreCompleters,
    );

    LogUtil.d(() => '''
      [PurchaseManager] beginRestoreSession:
      - createdAt: ${_activeSession!.createdAt.toIso8601String()}
      - idleTimeout: $idleTimeout
      - window: $acceptWindow
      - products to restore: ${restoreCompleters.keys.join(', ')}
    ''');
    return _activeSession!;
  }

  void _endSessionInternal({required String reason, required String cause}) {
    if (_activeSession == null) return;
    LogUtil.d(() => '[PurchaseManager] endSession: $reason');
    
    // Complete any pending completers with timeout error
    final session = _activeSession!;
    if (session.completer != null && !session.completer!.isCompleted) {
      // That purchase is over, so a new tap must not be refused as "already
      // in progress" (on 56 every retap was, until the user left the page).
      for (final productId in session.productIds) {
        _pendingPurchases.remove(productId);
      }
      session.completer!.completeError(PurchaseSessionEnded(cause, reason));
    }
    if (session.restoreCompleters != null) {
      for (final completer in session.restoreCompleters!.values) {
        if (!completer.isCompleted) {
          completer.completeError(PurchaseSessionEnded(cause, 'restore: $reason'));
        }
      }
    }
    
    session.dispose();
    _activeSession = null;
  }

  /// --- purchaseStream handler ----------------------------------------------

  Future<void> _handlePurchaseUpdates(
      List<PurchaseDetails> purchaseDetailsList,
      ) async {
    final session = _activeSession;
    // Nobody is waiting (the purchase timed out, the page was left, or its
    // result was already given): a purchase Play finishes now used to be
    // dropped, and Play refunds it after three days without the circle.
    if (_recoversUnfinished && !_isWaiting(session)) {
      unawaited(_recoverUnfinished(purchaseDetailsList, source: 'late'));
      return;
    }
    if (session == null) return;

    _evictSeenKeys();
    final unrouted = <PurchaseDetails>[];

    for (final purchaseDetails in purchaseDetailsList) {
      try {
        // Log raw event (always), but avoid flooding by txKey dedupe.
        final txKey = _buildTxKey(purchaseDetails);
        if (_markSeen(txKey)) {
          LogUtil.d(() => '''
            [PurchaseManager] Purchase update:
            - txKey: $txKey
            - productID: ${purchaseDetails.productID}
            - purchaseID: ${purchaseDetails.purchaseID}
            - status: ${purchaseDetails.status}
            - transactionDate: ${purchaseDetails.transactionDate}
            - localVerificationData: ${purchaseDetails.verificationData.localVerificationData}
            - source: ${purchaseDetails.verificationData.source}
            - pendingCompletePurchase: ${purchaseDetails.pendingCompletePurchase}
          ''');
        } else {
          // Seen recently; skip verbose log.
          LogUtil.d(() => '[PurchaseManager] Purchase update duplicated (ignored log): txKey=$txKey status=${purchaseDetails.status}');
        }

        // Session routing filters
        if (!_shouldRouteToSession(purchaseDetails, session)) {
          LogUtil.d(() => '''
            [PurchaseManager] Purchase update rejected by routing filter:
            - txKey: $txKey
            - productID: ${purchaseDetails.productID}
            - status: ${purchaseDetails.status}
          ''');
          unrouted.add(purchaseDetails);
          continue;
        }

        LogUtil.d(() => '''
          [PurchaseManager] Purchase update accepted, processing:
          - txKey: $txKey
          - productID: ${purchaseDetails.productID}
          - status: ${purchaseDetails.status}
          - session type: ${session.type}
        ''');

        // For restore sessions, keep alive until idle timeout.
        if (session.type == _SessionType.restore) {
          session.touch(() {
            // auto end restore session by idle timeout
            _endSessionInternal(reason: 'restore idle timeout', cause: 'restore_idle');
          });
        }

        // Route & process only once per txKey per session window
        // (We already have global seen-txKey dedupe. This ensures stable behavior.)
        await _processRoutedPurchase(purchaseDetails);
      } catch (e, stack) {
        LogUtil.e(() => 'Error handling purchase update: $e\n$stack');
      }
    }
    // What the waiting purchase didn't take (an older purchase Play sent
    // along); only an unfinished one is recovered.
    if (_recoversUnfinished && unrouted.isNotEmpty) {
      unawaited(_recoverUnfinished(unrouted, source: 'late'));
    }
  }

  /// --- Unfinished purchases --------------------------------------------------

  bool get _recoversUnfinished =>
      debugRecoversUnfinished ?? (!kIsWeb && defaultTargetPlatform == TargetPlatform.android);

  /// True while a purchase sheet or a restore waits for Play's answer.
  static bool _isWaiting(_PurchaseSession? session) {
    if (session == null) return false;
    if (session.type == _SessionType.restore) return true;
    return session.completer != null && !session.completer!.isCompleted;
  }

  /// A purchase Play took that nobody here has finished: no relay has
  /// confirmed it (the relay acknowledges it when it does), so no circle came
  /// of it. Older purchases are all acknowledged, or Play refunded them.
  @visibleForTesting
  static bool isUnfinished(PurchaseDetails p) =>
      (p.status == PurchaseStatus.purchased || p.status == PurchaseStatus.restored) &&
      p.pendingCompletePurchase &&
      p.productID.isNotEmpty;

  /// A purchase the relay acknowledged without this app, which this phone
  /// started and never finished, so no circle came of it either. From
  /// 2026-12-14 the relay acknowledges a purchase nobody finished two days
  /// after it was made, before Play voids it (a Lithuanian trial was lost
  /// that way: paid, the app never reopened in three days); after that it
  /// is no longer [isUnfinished], but the buyer coming back should still get
  /// the circle.
  Future<bool> _acknowledgedButNotFinishedHere(PurchaseDetails p) async =>
      (p.status == PurchaseStatus.purchased || p.status == PurchaseStatus.restored) &&
      !p.pendingCompletePurchase &&
      p.productID.isNotEmpty &&
      await _startedHereNotFinished(p);

  /// This phone opened Play's sheet for [p]'s product (the intent stays on
  /// disk until a purchase of it goes through) and has not finished [p].
  Future<bool> _startedHereNotFinished(PurchaseDetails p) async {
    final debug = debugStartedHereNotFinished;
    if (debug != null) return debug(p);
    try {
      if (await PurchaseIntent.recall(p.productID) == null) return false;
      final token = PurchaseIdempotencyManager.getTransactionId(p);
      return token.isNotEmpty && !await PurchaseIdempotencyManager.isProcessed(token);
    } catch (e) {
      LogUtil.w(() => '[PurchaseManager] checking an acknowledged purchase failed: $e');
      return false;
    }
  }

  /// Asks Play for purchases nobody finished and finishes them: called after
  /// login and when the app comes back to the foreground. Paying in another
  /// app (a wallet, a bank) can get this one killed meanwhile, and Play does
  /// not send the purchase again on its own: on 2026-12-03 a trial paid
  /// while the app was away never reached the relay.
  /// [force] skips the 30-second spacing between asks.
  Future<void> recoverUnfinishedPurchases({String source = 'resume', bool force = false}) async {
    if (!_isInitialized || !_recoversUnfinished || _isWaiting(_activeSession)) return;
    final now = DateTime.now();
    final last = _lastUnfinishedQuery;
    if (!force && last != null && now.difference(last) < const Duration(seconds: 30)) return;
    _lastUnfinishedQuery = now;
    final List<PurchaseDetails> found;
    try {
      found = await (debugQueryUnfinished ?? _queryUnfinished)();
    } catch (e) {
      LogUtil.w(() => '[PurchaseManager] asking Play for unfinished purchases failed: $e');
      return;
    }
    await _recoverUnfinished(found, source: source);
  }

  Future<List<PurchaseDetails>> _queryUnfinished() async {
    final addition = _inAppPurchase.getPlatformAddition<InAppPurchaseAndroidPlatformAddition>();
    final response = await addition.queryPastPurchases();
    if (response.error != null) {
      LogUtil.w(() => '[PurchaseManager] queryPastPurchases: ${response.error}');
    }
    return response.pastPurchases;
  }

  Future<void> _recoverUnfinished(List<PurchaseDetails> purchases, {required String source}) async {
    for (final p in purchases) {
      // What Play's listener sends unasked is never one the relay acknowledged
      // meanwhile; those only turn up when Play is asked.
      final acknowledged = !isUnfinished(p);
      if (acknowledged && (source == 'late' || !await _acknowledgedButNotFinishedHere(p))) continue;
      final token = p.verificationData.serverVerificationData;
      final key = token.isNotEmpty ? token : _buildTxKey(p);
      final now = DateTime.now();
      final tried = _recoveryTried[key];
      if (tried != null && now.difference(tried) < _recoveryRetry) continue;
      _recoveryTried[key] = now;

      PurchaseProcessResponse? response;
      try {
        response = await (debugRecoverOne ?? _recoverOne)(p);
      } catch (e, stack) {
        LogUtil.e(() => '[PurchaseManager] recovering ${p.productID} failed: $e\n$stack');
        response = PurchaseProcessResponse(
          result: PurchaseProcessResult.error,
          detail: purchaseStatWord(e.runtimeType.toString()),
        );
      }
      if (response == null) {
        // Not possible yet (nobody logged in); the next login tries again.
        _recoveryTried.remove(key);
        continue;
      }
      // Play sending again a purchase this app already finished: nothing
      // was recovered (processPurchase has acknowledged it if needed).
      if (response.result == PurchaseProcessResult.alreadyProcessed) continue;

      final logicalId = SubscriptionPlatform.instance.resolveLogicalProductId(p.productID);
      final members = SubscriptionRegistry.instance.tierForProductId(logicalId)?.maxUsers;
      final ok = response.result == PurchaseProcessResult.success;
      Analytics.instance.capture('purchase_recovered', {
        'source': source,
        'ok': ok,
        if (acknowledged) 'acknowledged': true,
        if (members != null) 'members': members,
        if (!ok) 'detail': response.detail ?? response.result.name,
      });
      LogUtil.d(() => '[PurchaseManager] recovered ${p.productID} ($source): ${response!.result}');
      if (response.result == PurchaseProcessResult.success) {
        _recovered.add(RecoveredPurchase(
          productId: logicalId,
          verificationResult: response.verificationResult,
        ));
      }
    }
  }

  /// Confirms [p] with the relay and joins its circle, named as chosen
  /// before Play's sheet opened. Null when nobody is logged in.
  Future<PurchaseProcessResponse?> _recoverOne(PurchaseDetails p) async {
    if (LoginManager.instance.currentState.account == null) return null;
    final intent = await PurchaseIntent.recall(p.productID);
    final logicalId = SubscriptionPlatform.instance.resolveLogicalProductId(
      p.productID,
      pendingLogicalId: intent?.productId,
    );
    final response = await PurchaseService.instance.processPurchase(p, logicalProductId: logicalId);
    if (response.result == PurchaseProcessResult.success) {
      if (intent != null) await PurchaseIntent.applyCircleName(intent.circleName);
      await PurchaseIntent.forget(p.productID);
    }
    return response;
  }

  bool _shouldRouteToSession(PurchaseDetails p, _PurchaseSession session) {
    // 1) product filter
    if (session.type == _SessionType.purchase) {
      // Android may send canceled/error with empty productID (e.g. user dismisses
      // dialog, or billing fails with resultCode 3). Accept so we complete the
      // session and reset UI. iOS typically sends productID; no platform check.
      if ((p.status == PurchaseStatus.canceled || p.status == PurchaseStatus.error) &&
          p.productID.isEmpty &&
          session.productIds.length == 1) {
        LogUtil.d(() => '''
          [PurchaseManager] Accepting ${p.status} with empty productID (current purchase session):
          - session productId: ${session.productIds.single}
        ''');
        return true;
      }
      // Match by logical product id (on Android, p.productID is store id e.g. loc1.level1; resolve to logical id for comparison).
      final pendingLogical = session.productIds.length == 1 ? session.productIds.single : null;
      final resolvedLogical = SubscriptionPlatform.instance.resolveLogicalProductId(p.productID, pendingLogicalId: pendingLogical);
      if (!session.productIds.contains(resolvedLogical)) return false;

      // For purchase session, handle restored status specially
      // New purchases can come as "restored" with transactionReason="PURCHASE"
      if (p.status == PurchaseStatus.restored) {
        // Check transactionReason to determine if this is a new purchase
        final transactionReason = _parseTransactionReason(p);
        if (transactionReason == 'PURCHASE') {
          // This is a new purchase, accept it regardless of time window
          // The transactionDate might be old (from previous purchase attempt),
          // but transactionReason="PURCHASE" indicates it's a new purchase
          LogUtil.d(() => '''
            [PurchaseManager] Accepting restored status with transactionReason=PURCHASE:
            - productID: ${p.productID}
            - transactionDate: ${p.transactionDate}
            - transactionReason: $transactionReason
            - Skipping time window check for new purchase
          ''');
          // Return true immediately - skip all time window checks
          return true;
        } else {
          // transactionReason is not "PURCHASE" (could be "RENEWAL" or null)
          // Apply time window check to avoid processing old restores
          final txTime = _parseTransactionDate(p.transactionDate);
          if (txTime != null) {
            final minTime = session.createdAt.subtract(session.window);
            final maxTime = DateTime.now().add(session.window);
            final isWithinWindow = !txTime.isBefore(minTime) && !txTime.isAfter(maxTime);
            if (!isWithinWindow) {
              // Out-of-window: either (1) active subscription re-sent, or (2) expired sub, user re-purchased.
              // If subscription has expired, treat as new purchase: accept and route to verify + joinCircle.
              final expired = PurchaseService.instance.isSubscriptionExpired(p);
              if (expired) {
                LogUtil.d(() => '''
                  [PurchaseManager] Accepting out-of-window restored (subscription expired, new purchase flow):
                  - productID: ${p.productID}
                  - transactionDate: ${p.transactionDate}
                  - transactionReason: $transactionReason
                ''');
                return true;
              }

              // Active subscription: user tapped purchase while already subscribed.
              LogUtil.d(() => '''
                [PurchaseManager] Rejecting restored status (out of time window):
                - productID: ${p.productID}
                - transactionDate: ${p.transactionDate}
                - transactionReason: $transactionReason
              ''');
              if (session.type == _SessionType.purchase) {
                _completeAlreadyOwned(p, reason: 'restored out of time window (likely existing subscription)');
              }
              return false;
            }
            // Within window - likely a renewal that should be processed
          } else {
            // If cannot parse time, check session age
            final age = DateTime.now().difference(session.createdAt);
            if (age > session.window) {
              LogUtil.d(() => '''
                [PurchaseManager] Rejecting restored status (session too old):
                - productID: ${p.productID}
                - session age: ${age.inSeconds}s
                - transactionReason: $transactionReason
              ''');
              return false;
            }
            // Recent session - likely a renewal
          }
        }
      }
    } else {
      // restore session: allow all productIds by default
      if (session.productIds.isNotEmpty && !session.productIds.contains(p.productID)) {
        return false;
      }
    }

    // 2) time window filter (for non-restored events in purchase session, or all events in restore session)
    if (session.type == _SessionType.purchase && p.status != PurchaseStatus.restored) {
      // Already checked above for restored, so skip here
    } else {
      final txTime = _parseTransactionDate(p.transactionDate);
      if (txTime != null) {
        final minTime = session.createdAt.subtract(session.window);
        final maxTime = DateTime.now().add(session.window);
        if (txTime.isBefore(minTime) || txTime.isAfter(maxTime)) {
          // Out-of-window (very likely an old restore)
          return false;
        }
      } else {
        // If cannot parse, for purchase session we are stricter: require it to be close in time by session age.
        if (session.type == _SessionType.purchase) {
          final age = DateTime.now().difference(session.createdAt);
          if (age > session.window) return false;
        }
      }
    }

    return true;
  }

  /// Complete current purchase session as "already owned".
  ///
  /// This is used when the store reports a restored/renewal transaction
  /// that is clearly older than the current purchase session window,
  /// which typically means the user already has an active subscription.
  void _completeAlreadyOwned(
    PurchaseDetails purchaseDetails, {
    required String reason,
  }) {
    final session = _activeSession;
    if (session == null ||
        session.type != _SessionType.purchase ||
        session.completer == null ||
        session.completer!.isCompleted) {
      return;
    }

    LogUtil.d(() => '''
      [PurchaseManager] Completing purchase as already owned:
      - productID: ${purchaseDetails.productID}
      - reason: $reason
    ''');

    // Tell caller that the entitlement already exists.
    session.completer!.complete(PurchaseResult.alreadyRestored());

    // Clear pending flag for this product.
    _pendingPurchases.remove(purchaseDetails.productID);

    // End session to clean up timers / state.
    _endSessionInternal(reason: reason, cause: 'already_owned');
  }

  DateTime? _parseTransactionDate(String? transactionDate) {
    if (transactionDate == null || transactionDate.isEmpty) return null;
    // transactionDate in plugin is often millis since epoch in string
    final millis = int.tryParse(transactionDate);
    if (millis != null) {
      // Some platforms use seconds; detect by magnitude.
      if (millis < 1000000000000) {
        // seconds
        return DateTime.fromMillisecondsSinceEpoch(millis * 1000);
      }
      return DateTime.fromMillisecondsSinceEpoch(millis);
    }
    // Try ISO8601 as fallback
    try {
      return DateTime.parse(transactionDate);
    } catch (_) {
      return null;
    }
  }

  /// Parse transactionReason from localVerificationData JSON
  /// 
  /// Returns "PURCHASE" for new purchases, "RENEWAL" for renewals, or null if not found
  String? _parseTransactionReason(PurchaseDetails purchaseDetails) {
    try {
      final localVerificationData = purchaseDetails.verificationData.localVerificationData;
      if (localVerificationData.isEmpty) {
        return null;
      }
      
      final json = jsonDecode(localVerificationData) as Map<String, dynamic>;
      return json['transactionReason'] as String?;
    } catch (e) {
      LogUtil.w(() => '[PurchaseManager] Failed to parse transactionReason: $e');
      return null;
    }
  }

  Future<void> _processRoutedPurchase(PurchaseDetails purchaseDetails) async {
    LogUtil.d(() => '''
      [PurchaseManager] _processRoutedPurchase called:
      - productID: ${purchaseDetails.productID}
      - status: ${purchaseDetails.status}
    ''');
    
    // Get transaction ID for idempotency check (your own helper)
    final transactionId = PurchaseIdempotencyManager.getTransactionId(purchaseDetails);

    switch (purchaseDetails.status) {
      case PurchaseStatus.pending:
        LogUtil.d(() => '[PurchaseManager] Handling pending status');
        _onPending(purchaseDetails);
        break;
      case PurchaseStatus.purchased:
        LogUtil.d(() => '[PurchaseManager] Handling purchased status');
        await _whileVerifying(() => _handlePurchased(purchaseDetails, transactionId));
        break;
      case PurchaseStatus.restored:
        LogUtil.d(() => '[PurchaseManager] Handling restored status');
        await _whileVerifying(() => _handleRestored(purchaseDetails, transactionId));
        break;
      case PurchaseStatus.error:
        LogUtil.d(() => '[PurchaseManager] Handling error status');
        await _handleError(purchaseDetails);
        break;
      case PurchaseStatus.canceled:
        LogUtil.d(() => '[PurchaseManager] Handling canceled status');
        await _handleCanceled(purchaseDetails);
        break;
    }
    
    LogUtil.d(() => '[PurchaseManager] _processRoutedPurchase completed');
  }

  /// Runs [verify] with [verifying] set when it answers this app's own
  /// purchase session (not a restore).
  Future<void> _whileVerifying(Future<void> Function() verify) async {
    final ownPurchase = _activeSession?.type == _SessionType.purchase;
    final run = ++_verifyRun;
    if (ownPurchase) {
      verifying.value = true;
      // Never keep someone on the page longer than this if the relay hangs.
      Future.delayed(const Duration(seconds: 60), () {
        if (_verifyRun == run) verifying.value = false;
      });
    }
    try {
      await verify();
    } finally {
      if (ownPurchase && _verifyRun == run) verifying.value = false;
    }
  }

  void _onPending(PurchaseDetails purchaseDetails) {
    LogUtil.d(() => 'Purchase pending: ${purchaseDetails.productID}');
    // UI state management is now handled by callers
  }

  /// --- Purchased / Restored processing (unchanged core, but invoked only when routed) ----

  Future<void> _handlePurchased(
      PurchaseDetails purchaseDetails,
      String transactionId,
      ) async {
    LogUtil.d(() => '''
      [PurchaseManager] Processing purchased:
      - productID: ${purchaseDetails.productID}
      - purchaseID: ${purchaseDetails.purchaseID}
      - transactionId: $transactionId
      - transactionDate: ${purchaseDetails.transactionDate}
      - pendingCompletePurchase: ${purchaseDetails.pendingCompletePurchase}
    ''');

    final pendingLogical = _activeSession != null &&
            _activeSession!.type == _SessionType.purchase &&
            _activeSession!.productIds.length == 1
        ? _activeSession!.productIds.single
        : null;
    final logicalProductId = SubscriptionPlatform.instance.resolveLogicalProductId(
      purchaseDetails.productID,
      pendingLogicalId: pendingLogical,
    );
    final response = await PurchaseService.instance.processPurchase(
      purchaseDetails,
      logicalProductId: logicalProductId,
    );

    LogUtil.d(() => '''
      [PurchaseManager] processPurchase completed:
      - productID: "${purchaseDetails.productID}"
      - result: ${response.result}
      - message: ${response.message}
      - hasVerificationResult: ${response.verificationResult != null}
      - relayUrl: ${response.verificationResult?.relayUrl ?? 'N/A'}
      - tenantId: ${response.verificationResult?.tenantId ?? 'N/A'}
    ''');

    // Complete the Future for purchaseProduct
    final session = _activeSession;
    if (session != null && 
        session.type == _SessionType.purchase && 
        session.completer != null &&
        !session.completer!.isCompleted) {
      if (response.result == PurchaseProcessResult.success ||
          response.result == PurchaseProcessResult.alreadyProcessed) {
        if (response.verificationResult != null) {
          session.completer!.complete(PurchaseResult.success(
            verificationResult: response.verificationResult!,
            purchaseDetails: purchaseDetails,
          ));
        } else {
          session.completer!.complete(PurchaseResult(
            success: true,
            purchaseDetails: purchaseDetails,
            isCanceled: false,
          ));
        }
      } else if (response.result == PurchaseProcessResult.subscriptionExpired) {
        session.completer!.complete(PurchaseResult.subscriptionExpired(
          message: response.message,
        ));
      } else {
        session.completer!.complete(PurchaseResult.error(
          response.message ?? 'Purchase processing failed',
          step: PurchaseStep.verifyFailed,
          detail: response.detail ?? response.result.name,
        ));
      }
      // Clear pending flag (use logical id so we clear the key we set in purchaseProduct).
      _pendingPurchases.remove(logicalProductId);
      _pendingPurchases.remove(purchaseDetails.productID);
      LogUtil.d(() => '[PurchaseManager] Purchase processed, pending flag cleared for: $logicalProductId');
    }
  }

  Future<void> _handleRestored(
      PurchaseDetails purchaseDetails,
      String transactionId,
      ) async {
    LogUtil.d(() => '''
      [PurchaseManager] _handleRestored called:
      - productID: ${purchaseDetails.productID}
      - transactionId: $transactionId
      - purchaseID: ${purchaseDetails.purchaseID}
    ''');

    // Determine if this is a new purchase or a restore based on session type
    // For subscriptions, new purchases can come as "restored" status
    // We need to use the correct processing method based on context
    final session = _activeSession;
    final bool isNewPurchase = session?.type == _SessionType.purchase;
    
    PurchaseProcessResponse response;
    final logicalProductId = SubscriptionPlatform.instance.resolveLogicalProductId(
      purchaseDetails.productID,
      pendingLogicalId: session != null &&
              session.type == _SessionType.purchase &&
              session.productIds.length == 1
          ? session.productIds.single
          : null,
    );
    if (isNewPurchase) {
      // New purchase that came as "restored" status - use processPurchase
      LogUtil.d(() => '''
        [PurchaseManager] Restored event in purchase session (new purchase):
        - productID: ${purchaseDetails.productID}
        - logicalProductId: $logicalProductId
      ''');
      response = await PurchaseService.instance.processPurchase(
        purchaseDetails,
        logicalProductId: logicalProductId,
      );
    } else {
      response = await PurchaseService.instance.processRestoredPurchase(
        purchaseDetails,
        logicalProductId: logicalProductId,
      );
    }

    LogUtil.d(() => '''
      [PurchaseManager] ${isNewPurchase ? 'processPurchase' : 'processRestoredPurchase'} completed:
      - productID: "${purchaseDetails.productID}"
      - result: ${response.result}
      - message: ${response.message}
      - hasVerificationResult: ${response.verificationResult != null}
    ''');

    // Complete the Future based on session type
    if (session != null) {
      if (session.type == _SessionType.restore &&
          session.restoreCompleters != null) {
        // On Android, purchaseDetails.productID is store id (e.g. loc1.level1); complete both .monthly and .yearly completers.
        final keysToComplete = session.restoreCompleters!.containsKey(purchaseDetails.productID)
            ? [purchaseDetails.productID]
            : [
                '${purchaseDetails.productID}.monthly',
                '${purchaseDetails.productID}.yearly',
              ];
        for (final key in keysToComplete) {
          final completer = session.restoreCompleters![key];
          if (completer != null && !completer.isCompleted) {
            if (response.result == PurchaseProcessResult.success) {
              completer.complete(PurchaseResult.success(
                verificationResult: response.verificationResult!,
                purchaseDetails: purchaseDetails,
              ));
            } else if (response.result == PurchaseProcessResult.alreadyRestored) {
              completer.complete(PurchaseResult.alreadyRestored());
            } else {
              final message =
                  response.message ?? 'No purchase to restore for this product';
              completer.complete(PurchaseResult.error(message));
            }
          }
        }
      } else if (session.type == _SessionType.purchase) {
        // Handle restored event in purchase session (new purchase that came as "restored")
        if (session.completer != null && !session.completer!.isCompleted) {
          if (response.result == PurchaseProcessResult.success) {
            // Success with verification result
            session.completer!.complete(PurchaseResult.success(
              verificationResult: response.verificationResult!,
              purchaseDetails: purchaseDetails,
            ));
          } else if (response.result == PurchaseProcessResult.alreadyProcessed) {
            // Already processed - or re-delivered (circle was missing locally and re-joined)
            LogUtil.d(() => '''
              [PurchaseManager] Purchase already processed, completing as success:
              - productID: ${purchaseDetails.productID}
              - transactionId: $transactionId
              - hasVerificationResult: ${response.verificationResult != null}
            ''');
            if (response.verificationResult != null) {
              session.completer!.complete(PurchaseResult.success(
                verificationResult: response.verificationResult!,
                purchaseDetails: purchaseDetails,
              ));
            } else {
              session.completer!.complete(PurchaseResult(
                success: true,
                purchaseDetails: purchaseDetails,
                isCanceled: false,
              ));
            }
          } else if (response.result == PurchaseProcessResult.subscriptionExpired) {
            session.completer!.complete(PurchaseResult.subscriptionExpired(
              message: response.message,
            ));
          } else {
            session.completer!.complete(PurchaseResult.error(
              response.message ?? 'Purchase processing failed',
              step: PurchaseStep.verifyFailed,
              detail: response.detail ?? response.result.name,
            ));
          }
          // Clear pending flag immediately
          _pendingPurchases.remove(purchaseDetails.productID);
          LogUtil.d(() => '[PurchaseManager] Purchase processed (restored), pending flag cleared for: ${purchaseDetails.productID}');
        }
      }
    }
  }

  /// Returns a user-facing message for cancel, or null to use localized fallback.
  /// Android plugin often puts technical strings in error.message (e.g. "BillingResponse.userCanceled");
  /// filter those so UI shows ox_login.purchase_canceled instead.
  String? _userFriendlyCancelMessage(String? platformMessage) {
    if (platformMessage == null || platformMessage.trim().isEmpty) return null;
    final lower = platformMessage.toLowerCase();
    if (lower.contains('billingresponse')) {
      return null; // Technical identifier, not for end user
    }
    return platformMessage.trim();
  }

  /// True when the error represents user cancellation (so we can return
  /// [PurchaseResult.canceled] and align with [PurchaseStatus.canceled] path).
  /// - iOS StoreKit 2: code "storekit2_purchase_cancelled", message "This transaction has been cancelled by the user."
  /// - iOS StoreKit 1: SKError.Code.paymentCancelled = 2 → plugin may expose code "2".
  /// - Android: BillingResponseCode.USER_CANCELED = 1 → plugin may expose "1".
  bool _isUserCancelError(PurchaseDetails purchaseDetails) {
    final err = purchaseDetails.error;
    if (err == null) return false;
    final code = err.code.trim();
    if (code == '1' || code == '2') return true; // Android 1, iOS StoreKit 1 (2)
    if (code == 'storekit2_purchase_cancelled') return true; // iOS StoreKit 2
    final msg = err.message.toLowerCase();
    if (msg.contains('cancel')) return true;
    return false;
  }

  Future<void> _handleError(PurchaseDetails purchaseDetails) async {
    LogUtil.e(() => '''
      [PurchaseManager] Purchase error:
      - productID: ${purchaseDetails.productID}
      - purchaseID: ${purchaseDetails.purchaseID}
      - error code: ${purchaseDetails.error?.code}
      - error message: ${purchaseDetails.error?.message}
      - error details: ${purchaseDetails.error?.details}
      - pendingCompletePurchase: ${purchaseDetails.pendingCompletePurchase}
    ''');

    final session = _activeSession;
    final bool isPurchaseSession =
        session != null &&
        session.type == _SessionType.purchase &&
        session.completer != null &&
        !session.completer!.isCompleted;

    if (isPurchaseSession) {
      final productIdToClear = purchaseDetails.productID.isNotEmpty
          ? purchaseDetails.productID
          : (session.productIds.length == 1 ? session.productIds.single : null);

      if (_isUserCancelError(purchaseDetails)) {
        // Prefer platform message when user-friendly (e.g. iOS); Android often sends "BillingResponse.userCanceled" → use null so UI shows localized text.
        final cancelMessage = _userFriendlyCancelMessage(purchaseDetails.error?.message);
        session.completer!.complete(PurchaseResult.canceled(message: cancelMessage));
        if (productIdToClear != null) {
          _pendingPurchases.remove(productIdToClear);
          LogUtil.d(() => '[PurchaseManager] Purchase error treated as user cancel, pending flag cleared for: $productIdToClear');
        }
        return;
      }

      final errorMessage = purchaseDetails.error?.message ?? 'Purchase error';
      session.completer!.complete(PurchaseResult.error(
        errorMessage,
        code: purchaseDetails.error?.code,
        step: PurchaseStep.billingError,
        // Android puts the BillingResponse in the message ("BillingResponse.itemUnavailable").
        detail: purchaseStatWord(purchaseDetails.error?.message),
      ));
      if (productIdToClear != null) {
        _pendingPurchases.remove(productIdToClear);
        LogUtil.d(() => '[PurchaseManager] Purchase error handled, pending flag cleared for: $productIdToClear');
      }
      // Play won't sell it again because a purchase of it is still
      // unfinished (paid, app closed before the relay heard of it): finish
      // that one, and the page goes on to the circle.
      if (purchaseStatWord(purchaseDetails.error?.message) == 'itemAlreadyOwned') {
        recoverUnfinishedPurchases(source: 'already_owned', force: true).ignore();
      }
    }

    // Do NOT finish here. PurchaseService decides finish/shouldFinish policy.
  }

  Future<void> _handleCanceled(PurchaseDetails purchaseDetails) async {
    LogUtil.d(() => '''
      Purchase canceled by user:
      - productID: ${purchaseDetails.productID}
      - purchaseID: ${purchaseDetails.purchaseID}
      - pendingCompletePurchase: ${purchaseDetails.pendingCompletePurchase}
    ''');

    // Complete the Future for purchaseProduct
    final session = _activeSession;
    if (session != null &&
        session.type == _SessionType.purchase &&
        session.completer != null &&
        !session.completer!.isCompleted) {
      // Prefer platform message when user-friendly; filter technical strings (e.g. Android "BillingResponse.userCanceled").
      final cancelMessage = _userFriendlyCancelMessage(purchaseDetails.error?.message);
      session.completer!.complete(PurchaseResult.canceled(message: cancelMessage));
      // Clear pending flag: Android may send canceled with empty productID
      final productIdToClear = purchaseDetails.productID.isNotEmpty
          ? purchaseDetails.productID
          : (session.productIds.length == 1 ? session.productIds.single : null);
      if (productIdToClear != null) {
        _pendingPurchases.remove(productIdToClear);
        LogUtil.d(() => '[PurchaseManager] Purchase canceled, pending flag cleared for: $productIdToClear');
      }
    }

    // Do NOT finish here. PurchaseService decides finish/shouldFinish policy.
  }

  /// --- Lifecycle ------------------------------------------------------------

  void dispose() {
    _subscription?.cancel();
    _subscription = null;
    _lifecycle?.dispose();
    _lifecycle = null;
    _lastUnfinishedQuery = null;

    _endSessionInternal(reason: 'dispose', cause: 'dispose');
    _pendingPurchases.clear();
    SubscriptionProductPrices.instance.clear();

    _seenTxKeys.clear();
    _isInitialized = false;

    LogUtil.d(() => 'PurchaseManager disposed');
  }

  bool get isInitialized => _isInitialized;

  /// True while a purchase in this app waits for Play's answer.
  bool get isPurchaseWaiting =>
      _activeSession?.type == _SessionType.purchase && _isWaiting(_activeSession);

  /// --- Public operations ----------------------------------------------------

  /// Purchase a product
  /// 
  /// Returns a [Future<PurchaseResult>] that completes when the purchase is processed.
  /// The Future will complete with:
  /// - [PurchaseResult.success] if purchase succeeds
  /// - [PurchaseResult.error] if purchase fails
  /// - [PurchaseResult.canceled] if user cancels
  /// 
  /// **Usage:**
  /// ```dart
  /// final result = await PurchaseManager.instance.purchaseProduct('product_id');
  /// if (result.success) {
  ///   // Handle success
  ///   print('Relay URL: ${result.verificationResult?.relayUrl}');
  /// } else {
  ///   // Handle error
  ///   print('Error: ${result.errorMessage}');
  /// }
  /// ```
  ///
  /// Clears pending purchase state for [productId] and ends the current purchase
  /// session if it matches. Call when the user leaves the checkout page without
  /// completing (e.g. Navigator.pop). Ensures re-entering the flow does not show
  /// "Purchase already in progress". On Android, dismissing the native dialog
  /// does not send any stream event, so pending state can stick without this.
  void clearPendingPurchase(String productId) {
    // Already paid, only the relay's answer is missing: let it finish.
    if (verifying.value && _activeSession?.productIds.contains(productId) == true) return;
    if (_pendingPurchases.remove(productId) != true) return;
    final session = _activeSession;
    if (session != null &&
        session.type == _SessionType.purchase &&
        session.productIds.contains(productId) &&
        session.completer != null &&
        !session.completer!.isCompleted) {
      session.completer!.complete(PurchaseResult.canceled()); // no platform message when user left page
      LogUtil.d(() => '[PurchaseManager] clearPendingPurchase: completed session with canceled for: $productId');
    }
    if (_activeSession != null && _activeSession!.productIds.contains(productId)) {
      _endSessionInternal(reason: 'clearPendingPurchase (user left checkout)', cause: 'left_checkout');
    }
  }

  /// Query product details from the store for UI display (e.g. localized price).
  /// On Android, [productId] is logical (e.g. loc1.level1.monthly); we query by store id (loc1.level1).
  Future<ProductDetails?> getProductDetails(String productId) async {
    try {
      final available = await _inAppPurchase.isAvailable();
      if (!available) return null;
      final idToQuery =
          SubscriptionPlatform.instance.storeProductIdForQuery(productId) ??
              productId;
      final response = await _inAppPurchase.queryProductDetails({idToQuery});
      if (response.error != null || response.productDetails.isEmpty) return null;
      return response.productDetails.first;
    } catch (_) {
      return null;
    }
  }

  /// Query multiple product details at once. Returns map by product id (logical id on Android).
  Future<Map<String, ProductDetails>> getProductDetailsSet(Set<String> productIds) async {
    final result = <String, ProductDetails>{};
    if (productIds.isEmpty) return result;
    try {
      final available = await _inAppPurchase.isAvailable();
      if (!available) return result;
      final idsToQuery = productIds
          .map((id) =>
              SubscriptionPlatform.instance.storeProductIdForQuery(id) ?? id)
          .toSet();
      final response = await _inAppPurchase.queryProductDetails(idsToQuery);
      if (response.error != null) return result;
      final byStoreId = <String, ProductDetails>{};
      for (final d in response.productDetails) {
        byStoreId[d.id] = d;
      }
      for (final logicalId in productIds) {
        final storeId =
            SubscriptionPlatform.instance.storeProductIdForQuery(logicalId) ??
                logicalId;
        final d = byStoreId[storeId];
        if (d != null) result[logicalId] = d;
      }
      return result;
    } catch (_) {
      return result;
    }
  }

  /// Localized price string for UI (e.g. "\$5.99" or "¥38"). Returns null if unavailable.
  Future<String?> getProductPrice(String productId) async {
    final d = await getProductDetails(productId);
    return d?.price;
  }

  /// Localized price strings for UI. Returns map productId -> price string.
  Future<Map<String, String>> getProductPrices(Set<String> productIds) async {
    final details = await getProductDetailsSet(productIds);
    return details.map((id, d) => MapEntry(id, d.price));
  }

  /// [useTrial]: buy the yearly plan's free-trial offer if Play still offers
  /// it to this account; the paywall passes true only when it showed the trial.
  Future<PurchaseResult> purchaseProduct(String productId, {bool useTrial = false}) async {
    LogUtil.d(() => '[PurchaseManager] Starting purchase for product: $productId');

    if (_pendingPurchases[productId] == true) {
      LogUtil.w(() => '[PurchaseManager] Purchase already in progress for product: $productId');
      return PurchaseResult.error('Purchase already in progress. Please wait...', step: PurchaseStep.inProgress);
    }

    _pendingPurchases[productId] = true;
    
    // Create completer to return result
    final completer = Completer<PurchaseResult>();
    
    // Helper to complete and clear pending flag
    void completeAndClear(PurchaseResult result) {
      if (!completer.isCompleted) {
        completer.complete(result);
      }
      // Clear pending flag immediately when completer is completed
      _pendingPurchases[productId] = false;
      LogUtil.d(() => '[PurchaseManager] Purchase completed and pending flag cleared for: $productId');
    }
    
    try {
      // Create purchase session BEFORE initiating purchase.
      _beginPurchaseSession(
        productId: productId,
        completer: completer,
      );

      final bool isAvailable = await _inAppPurchase.isAvailable();
      if (!isAvailable) {
        completeAndClear(PurchaseResult.error('Store not available', step: PurchaseStep.storeUnavailable));
        return completer.future;
      }

      // On Android, query by store product id (e.g. loc1.level1) not logical id (loc1.level1.monthly).
      final productIdToQuery =
          SubscriptionPlatform.instance.storeProductIdForQuery(productId) ??
              productId;
      final ProductDetailsResponse productDetailResponse =
          await _inAppPurchase.queryProductDetails({productIdToQuery});

      if (productDetailResponse.error != null) {
        completeAndClear(PurchaseResult.error(
          'Failed to query product details. Please try again.',
          step: PurchaseStep.queryFailed,
          detail: purchaseStatWord(productDetailResponse.error?.code),
        ));
        return completer.future;
      }

      if (productDetailResponse.productDetails.isEmpty) {
        completeAndClear(PurchaseResult.error(
          'Product not found. Please check if the product is configured correctly.',
          step: PurchaseStep.productNotFound,
        ));
        return completer.future;
      }

      // On Android with product+plan, store returns 2 details per product (same id); pick the one
      // matching the requested base plan so confirmation dialog shows correct price/description.
      final ProductDetails productDetails = _productDetailsForPurchase(
        productDetailResponse.productDetails,
        productId,
        useTrial: useTrial,
      );

      final PurchaseParam purchaseParam = PurchaseParam(
        productDetails: productDetails,
      );

      final bool success = await _inAppPurchase.buyNonConsumable(
        purchaseParam: purchaseParam,
      );

      if (!success) {
        // The plugin drops Play's response code here, so there is no detail.
        completeAndClear(PurchaseResult.error(
          'Failed to initiate purchase. Please try again.',
          step: PurchaseStep.launchFailed,
        ));
        return completer.future;
      }

      // If no stream event arrives (e.g. on Android, plugin may not forward USER_CANCELED
      // when user dismisses the dialog), the caller can clear state by leaving the
      // checkout page (dispose → clearPendingPurchase). We only use a long timeout
      // here to avoid the Future hanging forever on real hangs.
      // An hour, not five minutes: adding a card, a bank code or a wallet
      // approval inside Play's sheet can take longer, and giving up at five
      // minutes lost buyers who were still paying (5 users, 2026-12-03..06).
      Future.delayed(const Duration(hours: 1), () {
        if (!completer.isCompleted) {
          completeAndClear(PurchaseResult.error('Purchase timeout. Please try again.', step: PurchaseStep.timeout));
          _endSessionInternal(reason: 'purchase timeout', cause: 'timeout');
        }
      });

      return completer.future;
    } catch (e, stack) {
      LogUtil.e(() => '''
        [PurchaseManager] Error in purchaseProduct:
        - productId: $productId
        - error: $e
        - stack: $stack
      ''');

      var message = 'Failed to initiate purchase. Please try again.';
      if (e is PlatformException) {
        message = e.message ?? message;
      }
      completeAndClear(PurchaseResult.error(
        message,
        step: e is PlatformException ? PurchaseStep.platformException : PurchaseStep.unexpected,
        detail: purchaseStatWord(e is PlatformException ? e.code : e.runtimeType.toString()),
      ));
      return completer.future;
    }
  }

  /// Delay after platform restore to allow all [PurchaseStatus.restored] events to arrive.
  /// StoreKit can deliver events late (e.g. after user returns from Apple subscription UI),
  /// so we wait a bit before treating "no event" as "no purchase to restore".
  static const Duration _restoreSettlingDuration = Duration(seconds: 8);

  Future<List<PurchaseResult>> restorePurchases({
    Set<String>? productIds,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    LogUtil.d(() => '[PurchaseManager] restorePurchases() called');

    // If caller doesn't specify products, use all configured subscription productIds.
    productIds ??= SubscriptionRegistry.instance.allProductIds;
    if (productIds.isEmpty) return [];

    // One completer per productId we care about.
    final restoreCompleters = <String, Completer<PurchaseResult>>{};
    for (final productId in productIds) {
      restoreCompleters[productId] = Completer<PurchaseResult>();
    }

    // idleTimeout must be longer than our settling period, otherwise the session
    // would auto-end and completeError remaining completers before we mark them
    // as "no purchase to restore".
    final settling =
        timeout > _restoreSettlingDuration ? _restoreSettlingDuration : timeout;
    final idleTimeout = settling + const Duration(seconds: 2);

    final session = _beginRestoreSession(
      restoreCompleters: restoreCompleters,
      idleTimeout: idleTimeout,
    );
    // A purchase started meanwhile ends this session and fails these; they
    // are read below, so don't report that as an uncaught error.
    for (final completer in restoreCompleters.values) {
      completer.future.ignore();
    }

    await _inAppPurchase.restorePurchases();

    // Wait for restored events to arrive. StoreKit only emits for products the user owns;
    // the rest never complete, so we must not wait for all completers.
    await Future.delayed(settling);

    // Complete any product that did not get a restored event (no purchase to restore)
    const noRestoreMessage = 'No purchase to restore for this product';
    for (final entry in restoreCompleters.entries) {
      if (!entry.value.isCompleted) {
        entry.value.complete(PurchaseResult.error(noRestoreMessage));
        LogUtil.d(() => '[PurchaseManager] No restored event for product: ${entry.key}');
      }
    }

    final futures = restoreCompleters.values.map((c) => c.future).toList();
    List<PurchaseResult> results;
    try {
      results = await Future.wait(futures, eagerError: false)
          .timeout(const Duration(seconds: 5));
    } catch (e) {
      results = [];
      for (final c in restoreCompleters.values) {
        try {
          results.add(await c.future);
        } catch (_) {
          results.add(PurchaseResult.error(e.toString()));
        }
      }
    } finally {
      // Only if it is still this restore's session. A purchase may have
      // started while it settled (tap "Restore", go back, start the trial):
      // ending that one too failed it while Play's sheet was open, and the
      // payment that followed found no session (56, 2026-12-02).
      if (identical(_activeSession, session)) {
        _endSessionInternal(reason: 'restore completed', cause: 'restore_done');
      }
    }

    return results;
  }

  /// --- Dedupe helpers -------------------------------------------------------

  String _buildTxKey(PurchaseDetails p) {
    // Prefer your idempotency manager output (often originalTransactionId / transactionId / purchaseID)
    final t = PurchaseIdempotencyManager.getTransactionId(p);
    if (t.isNotEmpty) return 'tx:$t:${p.productID}';

    final pid = p.purchaseID ?? '';
    if (pid.isNotEmpty) return 'pid:$pid:${p.productID}';

    final raw = p.verificationData.serverVerificationData;
    if (raw.isNotEmpty) return 'rcpt:${raw.hashCode}:${p.productID}';

    return 'fallback:${p.transactionDate ?? ''}:${p.productID}';
  }

  /// Returns true if first time seen in retention window (good for verbose log),
  /// false if duplicated.
  bool _markSeen(String txKey) {
    final now = DateTime.now();
    final last = _seenTxKeys[txKey];
    _seenTxKeys[txKey] = now;
    if (last == null) return true;
    return now.difference(last) > const Duration(seconds: 3);
  }

  void _evictSeenKeys() {
    final now = DateTime.now();
    final keys = _seenTxKeys.keys.toList(growable: false);
    for (final k in keys) {
      final t = _seenTxKeys[k];
      if (t == null) continue;
      if (now.difference(t) > _seenRetention) {
        _seenTxKeys.remove(k);
      }
    }
  }
}