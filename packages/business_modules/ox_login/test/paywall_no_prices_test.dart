import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:in_app_purchase_platform_interface/in_app_purchase_platform_interface.dart';
import 'package:ox_common/navigator/navigator.dart';
import 'package:ox_common/purchase/purchase_manager.dart';
import 'package:ox_common/purchase/purchase_stats.dart';
import 'package:ox_common/purchase/subscription_group.dart';
import 'package:ox_common/purchase/subscription_period.dart';
import 'package:ox_common/purchase/subscription_product_prices.dart';
import 'package:ox_common/purchase/subscription_registry.dart';
import 'package:ox_localizable/ox_localizable.dart';
import 'package:ox_login/component/circle_checkout.dart';
import 'package:ox_login/component/play_unavailable_notice.dart';
import 'package:ox_login/page/subscribe_page.dart';

/// Play's price query, answered when the test says: with no products (Play
/// doesn't sell to this account or country), or never.
class _FakeBilling extends InAppPurchasePlatform {
  /// Made inside each test, so it completes in the test's fake time.
  late Completer<void> answer;

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<ProductDetailsResponse> queryProductDetails(Set<String> identifiers) async {
    await answer.future;
    return ProductDetailsResponse(productDetails: const [], notFoundIDs: identifiers.toList());
  }
}

late _FakeBilling _billing;

final _tier = SubscriptionRegistry.instance.tiersForGroup(SubscriptionGroupIds.loc1)[1];

String _productId(SubscriptionPeriod period) =>
    SubscriptionRegistry.instance.productIdFor(SubscriptionGroupIds.loc1, _tier.id, period);

Widget _paywall() => MaterialApp(
      // Sizes (.px) are scaled against the app's navigator, as in the app.
      navigatorKey: OXNavigator.navigatorKey,
      home: SubscribePage(
        subscriptionGroupId: SubscriptionGroupIds.loc1,
        selectedTier: _tier,
        circleName: 'Our circle',
      ),
    );

Finder _text(String key) => find.textContaining(Localized.text(key), findRichText: true);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    // See ox_common's purchase_session_test: make InAppPurchase.instance
    // without the real Android plugin, then put the fake in its place.
    debugDefaultTargetPlatformOverride = TargetPlatform.fuchsia;
    PurchaseManager.instance;
    debugDefaultTargetPlatformOverride = null;
    InAppPurchasePlatform.instance = _billing = _FakeBilling();
  });

  tearDown(() => SubscriptionProductPrices.instance.clear());

  testWidgets('the buy button waits for the price, then gives way to the invite', (tester) async {
    _billing.answer = Completer<void>();
    await tester.pumpWidget(_paywall());
    await tester.pump();

    // Asking Play: "Loading…", and nothing to buy yet (a Mali user tapped
    // "Subscribe" nine times here and got "Product not found" each time).
    expect(_text('ox_common.loading'), findsOneWidget);
    expect(find.byType(PlayUnavailableNotice), findsNothing);
    await tester.tap(_text('ox_common.loading'));
    await tester.pump();
    expect(_text('ox_usercenter.processing'), findsNothing, reason: 'tapping "Loading…" starts no purchase');
    expect(_text('ox_common.loading'), findsOneWidget);

    _billing.answer.complete();
    await tester.pumpAndSettle();

    expect(find.byType(PlayUnavailableNotice), findsOneWidget);
    expect(_text('ox_common.loading'), findsNothing);
    expect(_text('ox_usercenter.restore_purchases'), findsNothing, reason: 'the pay block is gone');
    expect(PurchaseManager.instance.lastPricesError, 'empty');
  });

  testWidgets('a Play that never answers still ends in the invite', (tester) async {
    _billing.answer = Completer<void>();
    await tester.pumpWidget(_paywall());
    await tester.pump(const Duration(seconds: 31));
    await tester.pumpAndSettle();

    expect(find.byType(PlayUnavailableNotice), findsOneWidget);
  });

  testWidgets('prices Play gave before keep the buy button', (tester) async {
    _billing.answer = Completer<void>();
    SubscriptionProductPrices.instance.updateFromMap({
      _productId(SubscriptionPeriod.monthly): r'$2.99',
      _productId(SubscriptionPeriod.yearly): r'$29.99',
    });
    await tester.pumpWidget(_paywall());
    await tester.pump();

    expect(find.byType(PlayUnavailableNotice), findsNothing);
    expect(_text('ox_common.loading'), findsNothing);
    expect(find.textContaining(r'$2.99', findRichText: true), findsWidgets);
    expect(_text('ox_usercenter.restore_purchases'), findsOneWidget);

    // Play answering later with nothing for this account clears the prices
    // (PurchaseManager.refreshPrices), and the page follows.
    _billing.answer.complete();
    await tester.pumpAndSettle();
    expect(find.byType(PlayUnavailableNotice), findsOneWidget);
  });

  group("a failure that means Play can't sell here is told in the user's language", () {
    test('no such product for this account', () {
      expect(
        CircleCheckout.playCantSell(PurchaseResult.error('Product not found.', step: PurchaseStep.productNotFound)),
        isTrue,
      );
    });

    test('billing unavailable on this phone', () {
      expect(
        CircleCheckout.playCantSell(PurchaseResult.error('x', step: PurchaseStep.billingError, detail: 'billingUnavailable')),
        isTrue,
      );
      expect(
        CircleCheckout.playCantSell(PurchaseResult.error('Store not available', step: PurchaseStep.storeUnavailable)),
        isTrue,
      );
    });

    test('other failures keep their message', () {
      expect(CircleCheckout.playCantSell(PurchaseResult.error('x', step: PurchaseStep.timeout)), isFalse);
      expect(
        CircleCheckout.playCantSell(PurchaseResult.error('x', step: PurchaseStep.billingError, detail: 'itemAlreadyOwned')),
        isFalse,
      );
    });
  });
}
