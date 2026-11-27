import 'package:flutter/foundation.dart';

/// Free trials Google Play is offering this user, by logical product id
/// (e.g. `loc1.level2.yearly` → 7 days).
///
/// Play only returns a trial offer to accounts that are eligible (never had
/// an XChat subscription), so a null value means "no trial for this user"
/// as well as "not loaded yet". Filled with the prices in
/// [PurchaseManager].
class SubscriptionTrials {
  SubscriptionTrials._();

  static final SubscriptionTrials instance = SubscriptionTrials._();

  final Map<String, ValueNotifier<int?>> _days = {};

  /// Whether Play offers this account a trial on any plan; the onboarding
  /// step bar drops its "subscribe" step then (the trial starts a step
  /// earlier).
  final ValueNotifier<bool> anyTrial$ = ValueNotifier<bool>(false);

  ValueNotifier<int?> daysNotifier(String productId) =>
      _days.putIfAbsent(productId, () => ValueNotifier<int?>(null));

  int? days(String productId) => _days[productId]?.value;

  void set(String productId, int? days) {
    daysNotifier(productId).value = days;
    anyTrial$.value = _days.values.any((n) => n.value != null);
  }
}
