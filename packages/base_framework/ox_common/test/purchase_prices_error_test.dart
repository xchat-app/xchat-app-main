import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:in_app_purchase_platform_interface/in_app_purchase_platform_interface.dart' show InAppPurchasePlatform;
import 'package:ox_common/purchase/purchase_manager.dart';

/// Play answering the price query the way the test says.
class _FakeBilling extends InAppPurchasePlatform {
  bool available = true;
  IAPError? error;
  bool empty = false;
  bool throws = false;

  @override
  Future<bool> isAvailable() async => available;

  @override
  Future<ProductDetailsResponse> queryProductDetails(Set<String> identifiers) async {
    if (throws) throw StateError('billing client gone');
    return ProductDetailsResponse(
      productDetails: [
        if (error == null && !empty)
          for (final id in identifiers)
            ProductDetails(id: id, title: id, description: '', price: r'$1', rawPrice: 1, currencyCode: 'USD'),
      ],
      notFoundIDs: empty ? identifiers.toList() : const [],
      error: error,
    );
  }
}

late _FakeBilling _billing;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    // See purchase_session_test: make InAppPurchase.instance without the
    // real Android plugin, then put the fake in its place.
    debugDefaultTargetPlatformOverride = TargetPlatform.fuchsia;
    PurchaseManager.instance;
    debugDefaultTargetPlatformOverride = null;
    InAppPurchasePlatform.instance = _billing = _FakeBilling();
  });

  setUp(() {
    _billing
      ..available = true
      ..error = null
      ..empty = false
      ..throws = false;
  });

  test('no reason when Play has the prices', () async {
    await PurchaseManager.instance.refreshAllPrices();
    expect(PurchaseManager.instance.lastPricesError, isNull);
  });

  test('billing not usable on this phone', () async {
    _billing.available = false;
    await PurchaseManager.instance.refreshAllPrices();
    expect(PurchaseManager.instance.lastPricesError, 'unavailable');
  });

  test("Play's error code, cut to a word", () async {
    _billing.error = IAPError(source: 'google_play', code: 'BillingResponse.serviceUnavailable', message: 'Service is down: try later');
    await PurchaseManager.instance.refreshAllPrices();
    expect(PurchaseManager.instance.lastPricesError, 'serviceUnavailable');
  });

  test('Play answered with none of the products', () async {
    _billing.empty = true;
    await PurchaseManager.instance.refreshAllPrices();
    expect(PurchaseManager.instance.lastPricesError, 'empty');
  });

  test('the query threw', () async {
    _billing.throws = true;
    await PurchaseManager.instance.refreshAllPrices();
    expect(PurchaseManager.instance.lastPricesError, 'StateError');
  });

  test('a later query that gets prices clears the reason', () async {
    _billing.available = false;
    await PurchaseManager.instance.refreshAllPrices();
    _billing.available = true;
    await PurchaseManager.instance.refreshAllPrices();
    expect(PurchaseManager.instance.lastPricesError, isNull);
  });
}
