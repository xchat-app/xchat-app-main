import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:in_app_purchase_platform_interface/in_app_purchase_platform_interface.dart' show InAppPurchasePlatform;
import 'package:ox_common/purchase/purchase_manager.dart';
import 'package:ox_common/purchase/purchase_stats.dart';

/// Play, as far as these tests need it: every product exists and its
/// purchase sheet opens, then nothing happens until the test says so.
class _FakeBilling extends InAppPurchasePlatform {
  final _updates = StreamController<List<PurchaseDetails>>.broadcast();

  @override
  Stream<List<PurchaseDetails>> get purchaseStream => _updates.stream;

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<ProductDetailsResponse> queryProductDetails(Set<String> identifiers) async {
    return ProductDetailsResponse(
      productDetails: [
        for (final id in identifiers)
          ProductDetails(id: id, title: id, description: '', price: r'$1', rawPrice: 1, currencyCode: 'USD'),
      ],
      notFoundIDs: const [],
    );
  }

  @override
  Future<bool> buyNonConsumable({required PurchaseParam purchaseParam}) async => true;

  @override
  Future<void> restorePurchases({String? applicationUserName}) async {}
}

const _trial = 'loc1.level2.yearly';
const _quickRestore = Duration(milliseconds: 200);

/// Lets the purchase reach Play's (fake) sheet.
Future<void> _settle() => Future<void>.delayed(const Duration(milliseconds: 20));

/// What [future] ended with so far: a result, an error, or null if waiting.
class _Outcome {
  _Outcome(Future<PurchaseResult> future) {
    future.then<void>((r) => result = r, onError: (Object e) => error = e);
  }

  PurchaseResult? result;
  Object? error;
  bool get done => result != null || error != null;
}

void main() {
  setUpAll(() {
    // Make InAppPurchase.instance without registering the real Android
    // plugin, then put the fake in its place.
    debugDefaultTargetPlatformOverride = TargetPlatform.fuchsia;
    PurchaseManager.instance;
    debugDefaultTargetPlatformOverride = null;
    InAppPurchasePlatform.instance = _FakeBilling();
  });

  test('a restore finishing leaves a purchase started meanwhile alone', () async {
    // Tap "Restore" on the paywall, go back, start the trial while the
    // restore is still waiting for Play (56: the trial failed 8 s later).
    final restore = PurchaseManager.instance.restorePurchases(productIds: {'loc1.level1.monthly'}, timeout: _quickRestore);
    final purchase = _Outcome(PurchaseManager.instance.purchaseProduct(_trial, useTrial: true));
    await restore;
    await _settle();

    expect(purchase.done, isFalse, reason: 'still waiting for Play, not ended by the restore');

    PurchaseManager.instance.clearPendingPurchase(_trial);
    await _settle();
    expect(purchase.result?.isCanceled, isTrue);
  });

  test('a purchase ended under it can be bought again at once', () async {
    final first = _Outcome(PurchaseManager.instance.purchaseProduct(_trial, useTrial: true));
    await _settle();

    final restore = PurchaseManager.instance.restorePurchases(productIds: {'loc1.level1.monthly'}, timeout: _quickRestore);
    await _settle();
    expect(first.error, isA<PurchaseSessionEnded>());
    expect((first.error as PurchaseSessionEnded).cause, 'replaced_by_restore');
    await restore;

    // Tapping again starts a purchase instead of "already in progress".
    final again = _Outcome(PurchaseManager.instance.purchaseProduct(_trial, useTrial: true));
    await _settle();
    expect(again.result?.step, isNot(PurchaseStep.inProgress));
    expect(again.done, isFalse);

    PurchaseManager.instance.clearPendingPurchase(_trial);
    await _settle();
    expect(again.result?.isCanceled, isTrue);
  });

  test('a second tap while the first is still open is refused as in progress', () async {
    final first = _Outcome(PurchaseManager.instance.purchaseProduct(_trial, useTrial: true));
    await _settle();
    final second = await PurchaseManager.instance.purchaseProduct(_trial, useTrial: true);
    expect(second.step, PurchaseStep.inProgress);
    expect(first.done, isFalse);

    PurchaseManager.instance.clearPendingPurchase(_trial);
    await _settle();
    expect(first.result?.isCanceled, isTrue);
  });
}
