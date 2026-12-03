import 'package:chatcore/chat-core.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:ox_common/analytics/analytics.dart';
import 'package:ox_common/component.dart';
import 'package:ox_common/log_util.dart';
import 'package:ox_common/login/circle_service.dart';
import 'package:ox_common/login/login_manager.dart';
import 'package:ox_common/navigator/navigator.dart';
import 'package:ox_common/purchase/purchase_manager.dart';
import 'package:ox_common/purchase/purchase_stats.dart';
import 'package:ox_common/purchase/subscription_period.dart';
import 'package:ox_common/purchase/subscription_registry.dart';
import 'package:ox_common/purchase/subscription_tier.dart';
import 'package:ox_common/utils/adapt.dart';
import 'package:ox_common/widgets/common_loading.dart';
import 'package:ox_common/widgets/common_toast.dart';
import 'package:ox_localizable/ox_localizable.dart';
import 'package:ox_module_service/ox_module_service.dart';

import '../controller/onboarding_controller.dart';
import '../page/circle_activated_page.dart';

/// Buying a circle, from whichever page offers it: the plan-size page when a
/// free trial starts there, or the subscribe page otherwise.
class CircleCheckout {
  CircleCheckout._();

  /// Runs Play's purchase for [tier]/[period] and, when it succeeds, names
  /// the new circle, waits for a new account's profile to go out and opens
  /// the circle-ready page. Returns false when nothing was bought (the page
  /// should let the user try again); a toast has said why.
  static Future<bool> buy(
    BuildContext context, {
    required String groupId,
    required SubscriptionTier tier,
    required SubscriptionPeriod period,
    required String circleName,
    required bool useTrial,
    required String from,
    OnboardingController? controller,
  }) async {
    final productId = SubscriptionRegistry.instance.productIdFor(groupId, tier.id, period);
    final props = <String, Object>{
      'members': tier.maxUsers,
      'period': period.name,
      'trial': useTrial,
      'from': from,
    };
    Analytics.instance.capture('purchase_started', props);

    // Between Play closing its sheet and the relay confirming, say that
    // something is happening (the page also blocks going back then).
    void onVerifying() {
      if (PurchaseManager.instance.verifying.value) OXLoading.show();
    }

    PurchaseManager.instance.verifying.addListener(onVerifying);
    // Set once Play and the relay said yes, so a later throw (naming the
    // circle, opening the next page) isn't counted as a failed purchase step.
    var bought = false;
    try {
      final PurchaseResult result;
      try {
        result = await PurchaseManager.instance.purchaseProduct(productId, useTrial: useTrial);
      } finally {
        PurchaseManager.instance.verifying.removeListener(onVerifying);
      }
      bought = result.success;
      if (!result.success) await OXLoading.dismiss();
      Analytics.instance.capture(result.success ? 'purchase_succeeded' : 'purchase_failed', {
        ...props,
        if (!result.success)
          'reason': result.isCanceled
              ? 'canceled'
              : result.isAlreadyRestored
                  ? 'already_purchased'
                  : result.isSubscriptionExpired
                      ? 'expired'
                      : 'error',
        if (!result.success && result.errorCode != null) 'code': result.errorCode!,
        // Which step it stopped at, and a fixed word narrowing it down.
        if (!result.success && result.step != null) 'step': result.step!.key,
        if (!result.success && result.detail != null) 'detail': result.detail!,
      });
      if (!context.mounted) return result.success;

      if (result.success) {
        OXLoading.show();
        await _applyCircleName(circleName);
        await _waitForProfile(controller);
        await OXLoading.dismiss();
        if (!context.mounted) return true;
        Navigator.of(context).popUntil((route) => route.isFirst);
        OXNavigator.pushPage(context, (context) => CircleActivatedPage(maxUsers: tier.maxUsers));
        return true;
      }

      final String message;
      if (result.isCanceled) {
        message = result.errorMessage ?? Localized.text('ox_login.purchase_canceled');
      } else if (result.isAlreadyRestored) {
        message = Localized.text('ox_login.already_purchased');
      } else if (result.isSubscriptionExpired) {
        message = result.errorMessage ?? 'Subscription has expired. Please tap again to renew.';
      } else {
        message = result.errorMessage ?? 'Purchase failed. Please try again.';
      }
      CommonToast.instance.show(context, message);
      return false;
    } catch (e, stack) {
      LogUtil.e(() => '[CircleCheckout] purchase of "$productId" failed: $e\n$stack');
      final String step;
      final String? detail;
      if (e is PurchaseSessionEnded) {
        // The purchase was still waiting when its session was ended.
        step = 'session_ended';
        detail = e.cause;
      } else {
        step = bought ? 'after_success' : 'unexpected';
        detail = purchaseStatWord(e.runtimeType.toString());
      }
      Analytics.instance.capture('purchase_failed', {
        ...props,
        'reason': 'exception',
        'step': step,
        if (detail != null) 'detail': detail,
      });
      await OXLoading.dismiss();
      if (context.mounted) {
        CommonToast.instance.show(context, 'Failed to initiate purchase. Please try again.');
      }
      return false;
    }
  }

  /// The purchase joins the new circle under a name made from its relay
  /// address. Give it the one chosen at the start. If that fails the default
  /// stays, and it can still be renamed in the circle's settings.
  static Future<void> _applyCircleName(String name) async {
    final circle = LoginManager.instance.currentCircle;
    if (circle == null || circle.name == name) return;
    try {
      if (CircleApi.isPaidRelay(circle.relayUrl)) {
        await CircleMemberService.sharedInstance.updateTenant(name: name);
      }
      await CircleService.updateCircleName(circle.id, name);
    } catch (e) {
      LogUtil.e(() => '[CircleCheckout] naming the new circle "$name" failed: $e');
    }
  }

  /// A new account's name goes out once its first circle connects
  /// ([OnboardingController.profilePublished]). Leaving before then would
  /// drop the controller with it, and the account would join as an npub.
  static Future<void> _waitForProfile(OnboardingController? controller) async {
    if (controller == null) return;
    try {
      await controller.profilePublished.timeout(const Duration(seconds: 30));
    } catch (e) {
      LogUtil.e(() => '[CircleCheckout] publishing the new account\'s profile failed: $e');
    }
  }

  /// Privacy Policy and Terms of Use, which store review requires next to a
  /// subscription. The sentence is a template so each language orders it.
  static Widget termsLinks(BuildContext context) {
    final linkColor = ColorToken.xChat.of(context);
    final mutedColor = ColorToken.onSurfaceVariant.of(context);
    final template = Localized.text('ox_login.checkout_agree_terms');
    void open(String url) =>
        OXModuleService.invoke('ox_common', 'gotoWebView', [context, url, null, null, null, null]);
    final links = [
      _TermsLink('{privacy_policy}', Localized.text('ox_login.privacy_policy'),
          () => open('https://0xchat.com/protocols/xchat-privacy-policy.html')),
      _TermsLink('{terms_of_service}', Localized.text('ox_login.terms_of_service'),
          () => open('https://0xchat.com/protocols/xchat-terms-of-use.html')),
    ]..sort((a, b) => template.indexOf(a.placeholder).compareTo(template.indexOf(b.placeholder)));

    final spans = <InlineSpan>[];
    var start = 0;
    for (final link in links) {
      final at = template.indexOf(link.placeholder, start);
      if (at == -1) continue;
      spans.add(TextSpan(text: template.substring(start, at)));
      spans.add(TextSpan(
        text: link.label,
        style: TextStyle(color: linkColor, decoration: TextDecoration.underline),
        recognizer: TapGestureRecognizer()..onTap = link.onTap,
      ));
      start = at + link.placeholder.length;
    }
    spans.add(TextSpan(text: template.substring(start)));

    return RichText(
      textAlign: TextAlign.center,
      text: TextSpan(style: TextStyle(color: mutedColor, fontSize: 12.px), children: spans),
    );
  }
}

class _TermsLink {
  _TermsLink(this.placeholder, this.label, this.onTap);

  final String placeholder;
  final String label;
  final VoidCallback onTap;
}
