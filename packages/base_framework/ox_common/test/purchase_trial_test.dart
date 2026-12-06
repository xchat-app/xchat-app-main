import 'package:flutter_test/flutter_test.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:in_app_purchase_android/billing_client_wrappers.dart';
import 'package:in_app_purchase_android/in_app_purchase_android.dart';
import 'package:ox_common/purchase/purchase_manager.dart';
import 'package:ox_common/purchase/subscription_trials.dart';

/// What Play returns for loc1.level2 once the trial is live, in the shape the
/// billing plugin gives it: one entry per base plan and per offer. Both trial
/// base plans are active: `monthly-trial` for this build, `yearly-trial` for
/// builds 53–61.
List<ProductDetails> _level2({bool eligibleForTrial = true}) {
  PricingPhaseWrapper phase(String period, String price, int micros) => PricingPhaseWrapper(
        billingCycleCount: period == 'P7D' ? 1 : 0,
        billingPeriod: period,
        formattedPrice: price,
        priceAmountMicros: micros,
        priceCurrencyCode: 'USD',
        recurrenceMode: period == 'P7D' ? RecurrenceMode.finiteRecurring : RecurrenceMode.infiniteRecurring,
      );
  final offers = <SubscriptionOfferDetailsWrapper>[
    // The trial offers first: the order Play uses is not documented, and the
    // first `monthly`/`yearly`-ish entry must not win by position.
    if (eligibleForTrial) ...[
      SubscriptionOfferDetailsWrapper(
        basePlanId: 'yearly-trial',
        offerId: 'free-7d',
        offerTags: const ['trial'],
        offerIdToken: 'token-yearly-trial',
        pricingPhases: [phase('P7D', 'Free', 0), phase('P1Y', r'$59.99', 59990000)],
      ),
      SubscriptionOfferDetailsWrapper(
        basePlanId: 'monthly-trial',
        offerId: 'free-7d',
        offerTags: const ['trial'],
        offerIdToken: 'token-trial',
        pricingPhases: [phase('P7D', 'Free', 0), phase('P1M', r'$5.99', 5990000)],
      ),
    ],
    SubscriptionOfferDetailsWrapper(
      basePlanId: 'yearly-trial',
      offerTags: const ['trial'],
      offerIdToken: 'token-yearly-trial-base',
      pricingPhases: [phase('P1Y', r'$59.99', 59990000)],
    ),
    SubscriptionOfferDetailsWrapper(
      basePlanId: 'monthly-trial',
      offerTags: const ['trial'],
      offerIdToken: 'token-monthly-trial-base',
      pricingPhases: [phase('P1M', r'$5.99', 5990000)],
    ),
    SubscriptionOfferDetailsWrapper(
      basePlanId: 'monthly',
      offerTags: const [],
      offerIdToken: 'token-monthly',
      pricingPhases: [phase('P1M', r'$5.99', 5990000)],
    ),
    SubscriptionOfferDetailsWrapper(
      basePlanId: 'yearly',
      offerTags: const [],
      offerIdToken: 'token-yearly',
      pricingPhases: [phase('P1Y', r'$59.99', 59990000)],
    ),
  ];
  return GooglePlayProductDetails.fromProductDetails(ProductDetailsWrapper(
    description: '',
    name: '6 members',
    productId: 'loc1.level2',
    productType: ProductType.subs,
    subscriptionOfferDetails: offers,
    title: '6 members',
  ));
}

String? _token(ProductDetails d) => (d as GooglePlayProductDetails).offerToken;

void main() {
  test('prices come from monthly and yearly, never from the trial', () async {
    final price = <String, String>{};
    final raw = <String, double>{};
    await PurchaseManager.debugFillPrices(_level2(), price, raw);
    expect(price['loc1.level2.yearly'], r'$59.99');
    expect(price['loc1.level2.monthly'], r'$5.99');
    expect(raw['loc1.level2.yearly'], 59.99);
    expect(raw['loc1.level2.monthly'], 5.99);
  });

  test('the trial is on the monthly plan, never on yearly', () async {
    await PurchaseManager.debugFillPrices(_level2(), {}, {});
    expect(SubscriptionTrials.instance.days('loc1.level2.monthly'), 7);
    expect(SubscriptionTrials.instance.days('loc1.level2.yearly'), isNull);
  });

  test('no trial offer from Play means no trial shown', () async {
    await PurchaseManager.debugFillPrices(_level2(eligibleForTrial: false), {}, {});
    expect(SubscriptionTrials.instance.days('loc1.level2.monthly'), isNull);
    expect(SubscriptionTrials.instance.days('loc1.level2.yearly'), isNull);
  });

  test('buys the monthly trial offer only when asked', () {
    expect(_token(PurchaseManager.debugPickForPurchase(_level2(), 'loc1.level2.monthly', useTrial: true)), 'token-trial');
    expect(_token(PurchaseManager.debugPickForPurchase(_level2(), 'loc1.level2.monthly')), 'token-monthly');
    expect(_token(PurchaseManager.debugPickForPurchase(_level2(), 'loc1.level2.yearly', useTrial: true)), 'token-yearly');
    expect(_token(PurchaseManager.debugPickForPurchase(_level2(), 'loc1.level2.yearly')), 'token-yearly');
  });

  test('asking for the trial when Play no longer offers it buys plain monthly', () {
    final pick = PurchaseManager.debugPickForPurchase(_level2(eligibleForTrial: false), 'loc1.level2.monthly', useTrial: true);
    expect(_token(pick), 'token-monthly');
  });

  test('builds 53–61 never show or buy the monthly trial base plan', () {
    // Their rule, verbatim: only `yearly-trial` is set aside, then exact
    // base plan ids pick the price shown and the plan bought.
    String? plan(ProductDetails d) {
      final g = d as GooglePlayProductDetails;
      return g.productDetails.subscriptionOfferDetails![g.subscriptionIndex!].basePlanId;
    }

    final list = _level2().where((d) => plan(d) != 'yearly-trial').toList();
    ProductDetails? monthly;
    for (final d in list) {
      if (plan(d) == 'monthly') monthly = d;
    }
    expect(_token(monthly!), 'token-monthly');
    expect(_token(list.firstWhere((d) => plan(d) == 'monthly')), 'token-monthly');
  });

  test('builds up to 52 ignore the trial base plan', () {
    // Their rule, verbatim: exact base plan id, last match wins for the
    // price shown, first match for the purchase.
    String? plan(ProductDetails d) {
      final g = d as GooglePlayProductDetails;
      return g.productDetails.subscriptionOfferDetails![g.subscriptionIndex!].basePlanId;
    }

    final list = _level2();
    ProductDetails? shown;
    for (final d in list) {
      if (plan(d) == 'yearly') shown = d;
    }
    final bought = list.firstWhere((d) => plan(d) == 'yearly');
    expect(shown!.price, r'$59.99');
    expect(_token(bought), 'token-yearly');
  });
}
