import 'package:flutter_test/flutter_test.dart';
import 'package:in_app_purchase_android/billing_client_wrappers.dart';
import 'package:ox_common/purchase/purchase_manager.dart';
import 'package:ox_common/purchase/purchase_stats.dart';

void main() {
  group('purchaseStatWord', () {
    test('keeps the BillingResponse name Android puts in the error message', () {
      // What the plugin sets as IAPError.message for a failed purchase.
      expect(purchaseStatWord(BillingResponse.itemUnavailable.toString()), 'itemUnavailable');
      expect(purchaseStatWord('BillingResponse.serviceUnavailable'), 'serviceUnavailable');
    });

    test('keeps an exception class, not its message', () {
      expect(purchaseStatWord('java.lang.IllegalStateException: Activity is null'), 'IllegalStateException');
      expect(purchaseStatWord('SocketException'), 'SocketException');
      expect(purchaseStatWord('_TypeError'), '_TypeError');
    });

    test('drops free text, so no message reaches the stats', () {
      expect(purchaseStatWord('Request failed with status 400: {"error":"bad token"}'), isNull);
      expect(purchaseStatWord('Invalid purchase for npub1abc'), isNull);
      expect(purchaseStatWord('wss://relay.example/aCc4RUjN'), isNull);
      expect(purchaseStatWord(''), isNull);
      expect(purchaseStatWord(null), isNull);
    });
  });

  test('every step has its own snake_case key', () {
    final keys = PurchaseStep.values.map((s) => s.key).toList();
    expect(keys.toSet().length, keys.length);
    for (final key in keys) {
      expect(key, matches(RegExp(r'^[a-z]+(_[a-z]+)*$')));
    }
  });

  test('a session ended under a waiting purchase says why in a fixed word', () {
    final e = PurchaseSessionEnded('left_checkout', 'clearPendingPurchase (user left checkout)');
    expect(e.cause, 'left_checkout');
    expect(e.toString(), contains('user left checkout'));
  });
}
