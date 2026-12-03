import 'dart:convert';

import 'package:chatcore/chat-core.dart';
import 'package:ox_cache_manager/ox_cache_manager.dart';
import 'package:ox_common/log_util.dart';
import 'package:ox_common/login/circle_service.dart';
import 'package:ox_common/login/login_manager.dart';
import 'package:ox_common/purchase/subscription_platform.dart';

/// What was being bought when Play's sheet opened: the plan and the circle
/// name chosen before it. Kept on disk until the purchase goes through,
/// because Play can finish a purchase after the app was closed (paying in a
/// wallet app), and the circle it gets then should still be the one asked for.
class PurchaseIntent {
  PurchaseIntent._();

  static const _prefix = 'purchase_intent.';

  /// Play reports the store id (loc1.level2 on Android), so key by that.
  static String _key(String productId) =>
      _prefix + (SubscriptionPlatform.instance.storeProductIdForQuery(productId) ?? productId);

  static Future<void> remember({required String productId, required String circleName}) async {
    try {
      await OXCacheManager.defaultOXCacheManager.saveForeverData(
        _key(productId),
        jsonEncode({'product': productId, 'name': circleName}),
      );
    } catch (e) {
      LogUtil.w(() => '[PurchaseIntent] could not keep the intent for $productId: $e');
    }
  }

  /// The plan and circle name last chosen for [productId] (a store or a
  /// logical id), or null.
  static Future<({String productId, String circleName})?> recall(String productId) async {
    try {
      final raw = await OXCacheManager.defaultOXCacheManager.getForeverData(_key(productId));
      if (raw is! String || raw.isEmpty) return null;
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final product = map['product'];
      final name = map['name'];
      if (product is! String || name is! String) return null;
      return (productId: product, circleName: name);
    } catch (e) {
      LogUtil.w(() => '[PurchaseIntent] could not read the intent for $productId: $e');
      return null;
    }
  }

  static Future<void> forget(String productId) async {
    try {
      await OXCacheManager.defaultOXCacheManager.removeData(_key(productId));
    } catch (_) {}
  }

  /// A purchase joins the new circle under a name made from its relay
  /// address; give it [name], the one chosen at the start. If that fails the
  /// default stays, and it can still be renamed in the circle's settings.
  static Future<void> applyCircleName(String name) async {
    final circle = LoginManager.instance.currentCircle;
    if (circle == null || name.isEmpty || circle.name == name) return;
    try {
      if (CircleApi.isPaidRelay(circle.relayUrl)) {
        await CircleMemberService.sharedInstance.updateTenant(name: name);
      }
      await CircleService.updateCircleName(circle.id, name);
    } catch (e) {
      LogUtil.e(() => '[PurchaseIntent] naming the new circle "$name" failed: $e');
    }
  }
}
