import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:in_app_purchase_platform_interface/in_app_purchase_platform_interface.dart' show InAppPurchasePlatform;
import 'package:ox_common/purchase/purchase_manager.dart';
import 'package:ox_common/purchase/purchase_service.dart';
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

  /// What Play's purchase listener would get.
  void send(List<PurchaseDetails> purchases) => _updates.add(purchases);
}

late _FakeBilling _billing;

/// A purchase as Play reports it; unacknowledged = the relay never confirmed it.
PurchaseDetails _paid(
  String token, {
  bool acknowledged = false,
  PurchaseStatus status = PurchaseStatus.purchased,
}) =>
    PurchaseDetails(
      purchaseID: 'GPA.$token',
      productID: _trial,
      verificationData: PurchaseVerificationData(
        localVerificationData: '{}',
        serverVerificationData: token,
        source: 'google_play',
      ),
      transactionDate: '${DateTime.now().millisecondsSinceEpoch}',
      status: status,
    )..pendingCompletePurchase = !acknowledged;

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
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    // Make InAppPurchase.instance without registering the real Android
    // plugin, then put the fake in its place.
    debugDefaultTargetPlatformOverride = TargetPlatform.fuchsia;
    PurchaseManager.instance;
    debugDefaultTargetPlatformOverride = null;
    InAppPurchasePlatform.instance = _billing = _FakeBilling();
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

  group('a purchase Play finished with nobody waiting', () {
    // Tokens of the purchases handed to the relay, and what it answers.
    final confirmed = <String>[];
    PurchaseProcessResponse? Function(PurchaseDetails) answer =
        (_) => PurchaseProcessResponse(result: PurchaseProcessResult.success);
    final recovered = <RecoveredPurchase>[];
    late StreamSubscription<RecoveredPurchase> listening;

    setUp(() async {
      PurchaseManager.debugRecoversUnfinished = true;
      PurchaseManager.debugRecoverOne = (p) async {
        confirmed.add(p.verificationData.serverVerificationData);
        return answer(p);
      };
      PurchaseManager.debugQueryUnfinished = () async => [];
      PurchaseManager.debugStartedHereNotFinished = (_) async => false;
      await PurchaseManager.instance.initialize();
      listening = PurchaseManager.instance.recovered.listen(recovered.add);
    });

    tearDown(() async {
      await listening.cancel();
      PurchaseManager.instance.dispose();
      PurchaseManager.debugRecoversUnfinished = null;
      PurchaseManager.debugRecoverOne = null;
      PurchaseManager.debugQueryUnfinished = null;
      PurchaseManager.debugStartedHereNotFinished = null;
      confirmed.clear();
      recovered.clear();
      answer = (_) => PurchaseProcessResponse(result: PurchaseProcessResult.success);
    });

    test('arriving after the page stopped waiting still gets its circle', () async {
      final purchase = _Outcome(PurchaseManager.instance.purchaseProduct(_trial, useTrial: true));
      await _settle();
      PurchaseManager.instance.clearPendingPurchase(_trial); // left the page / wait over
      await _settle();
      expect(purchase.result?.isCanceled, isTrue);

      // Before: dropped, and Play refunds it after three days.
      _billing.send([_paid('late-1')]);
      await _settle();
      expect(confirmed, ['late-1']);
      expect(recovered.single.productId, _trial);
    });

    test('arriving after Play already answered this sheet still gets its circle', () async {
      final purchase = _Outcome(PurchaseManager.instance.purchaseProduct(_trial, useTrial: true));
      await _settle();
      _billing.send([_paid('closed-1', status: PurchaseStatus.canceled)]);
      await _settle();
      expect(purchase.result?.isCanceled, isTrue);

      _billing.send([_paid('late-2')]);
      await _settle();
      expect(confirmed, ['late-2']);
    });

    test('one the relay already confirmed, or not paid yet, is left alone', () async {
      _billing.send([
        _paid('old-1', acknowledged: true),
        _paid('cash-1', status: PurchaseStatus.pending),
      ]);
      await _settle();
      expect(confirmed, isEmpty);
      expect(PurchaseManager.isUnfinished(_paid('cash-1', status: PurchaseStatus.pending)), isFalse);
    });

    test('sent twice (Play again, then the query), it is confirmed once', () async {
      _billing.send([_paid('twice-1')]);
      _billing.send([_paid('twice-1')]);
      await _settle();
      PurchaseManager.debugQueryUnfinished = () async => [_paid('twice-1')];
      await PurchaseManager.instance.recoverUnfinishedPurchases(force: true);
      expect(confirmed, ['twice-1']);
      expect(recovered, hasLength(1));
    });

    test('Play is asked only when no sheet waits, and not more than every 30 s', () async {
      var asked = 0;
      PurchaseManager.debugQueryUnfinished = () async {
        asked++;
        return [_paid('query-1'), _paid('query-old', acknowledged: true)];
      };

      final waiting = _Outcome(PurchaseManager.instance.purchaseProduct(_trial, useTrial: true));
      await _settle();
      await PurchaseManager.instance.recoverUnfinishedPurchases(force: true);
      expect(asked, 0, reason: "what Play sends now is the open sheet's");

      PurchaseManager.instance.clearPendingPurchase(_trial);
      await _settle();
      expect(waiting.result?.isCanceled, isTrue);
      await PurchaseManager.instance.recoverUnfinishedPurchases(source: 'login', force: true);
      expect(asked, 1);
      expect(confirmed, ['query-1']);

      await PurchaseManager.instance.recoverUnfinishedPurchases(); // right after
      expect(asked, 1);
    });

    test('nobody logged in: tried again at the next login; a failure waits', () async {
      answer = (_) => null;
      PurchaseManager.debugQueryUnfinished = () async => [_paid('nologin-1')];
      await PurchaseManager.instance.recoverUnfinishedPurchases(force: true);
      expect(recovered, isEmpty);

      answer = (_) => PurchaseProcessResponse(
            result: PurchaseProcessResult.serverVerificationFailed,
            detail: 'network',
          );
      await PurchaseManager.instance.recoverUnfinishedPurchases(force: true);
      await PurchaseManager.instance.recoverUnfinishedPurchases(force: true);
      expect(confirmed, ['nologin-1', 'nologin-1'], reason: 'the failed try waits 10 min');
      expect(recovered, isEmpty);
    });

    test('one the relay acknowledged without the app still gets its circle if started here', () async {
      // The relay acknowledges a purchase nobody finished after two days, so
      // Play doesn't void it; the buyer opening the app later gets the circle.
      PurchaseManager.debugStartedHereNotFinished =
          (p) async => p.verificationData.serverVerificationData == 'relay-acked-1';
      PurchaseManager.debugQueryUnfinished = () async => [
            _paid('relay-acked-1', acknowledged: true),
            _paid('elsewhere-1', acknowledged: true),
            _paid('acked-pending-1', acknowledged: true, status: PurchaseStatus.pending),
          ];
      await PurchaseManager.instance.recoverUnfinishedPurchases(force: true);
      expect(confirmed, ['relay-acked-1']);
      expect(recovered.single.productId, _trial);
    });

    test("an acknowledged one Play's listener sends unasked is left to the restore", () async {
      PurchaseManager.debugStartedHereNotFinished = (_) async => true;
      _billing.send([_paid('listener-acked-1', acknowledged: true)]);
      await _settle();
      expect(confirmed, isEmpty);
    });

    test('a purchase this app already finished is not shown as recovered', () async {
      answer = (_) => PurchaseProcessResponse(result: PurchaseProcessResult.alreadyProcessed);
      _billing.send([_paid('done-1')]);
      await _settle();
      expect(confirmed, ['done-1']);
      expect(recovered, isEmpty);
    });
  });
}
