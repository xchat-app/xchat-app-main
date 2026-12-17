import 'dart:async';

import 'package:ox_common/analytics/analytics.dart';
import 'package:ox_common/purchase/purchase_entry.dart';
import 'package:flutter/material.dart';
import 'package:ox_chat/page/session/find_people_page.dart';
import 'package:ox_common/component.dart';
import 'package:ox_common/navigator/navigator.dart';
import 'package:ox_common/purchase/purchase_manager.dart';
import 'package:ox_common/purchase/subscription_period.dart';
import 'package:ox_common/purchase/subscription_product_prices.dart';
import 'package:ox_common/purchase/subscription_registry.dart';
import 'package:ox_common/purchase/subscription_tier.dart';
import 'package:ox_common/purchase/subscription_trials.dart';
import 'package:ox_common/purchase/zero_price.dart';
import 'package:ox_common/utils/adapt.dart';
import 'package:ox_localizable/ox_localizable.dart';

import '../component/circle_checkout.dart';
import '../component/onboarding_step_bar.dart';
import '../controller/onboarding_controller.dart';
import 'subscribe_page.dart';

/// How many people the circle is for. The sizes carry no prices; the price
/// is shown once, for the chosen size, where it is paid.
///
/// When Play offers this account a free trial, this page is also where it
/// starts: above the button a timeline says what is free today and on which
/// date the chosen size is first charged (a month's price; the trial is on
/// the monthly plan), the button starts the trial, and "Pay yearly instead"
/// leads to [SubscribePage]. Without a trial it is a
/// step before [SubscribePage], which shows the prices. When Play has no
/// prices for this phone at all, it says so and offers the invite instead.
class CapacitySelectionPage extends StatefulWidget {
  const CapacitySelectionPage({
    super.key,
    required this.subscriptionGroupId,
    required this.circleName,
    this.controller,
  });

  final String subscriptionGroupId;

  /// Chosen on the previous page; applied to the circle once it is bought.
  final String circleName;

  /// Set for a new account; see [CircleNamePage.controller].
  final OnboardingController? controller;

  @override
  State<CapacitySelectionPage> createState() => _CapacitySelectionPageState();
}

class _CapacitySelectionPageState extends State<CapacitySelectionPage> {
  SubscriptionTier? _selectedTier;
  bool _isProcessing = false;

  /// Play has answered the first price query (prices or not).
  bool _pricesChecked = false;

  /// "Try again" asked Play for the prices once more and it hasn't answered.
  bool _retrying = false;

  /// On the chosen size's card, to scroll it into view on a small phone.
  final GlobalKey _selectedCardKey = GlobalKey();
  late final StreamSubscription<RecoveredPurchase> _recovered;

  late List<SubscriptionTier> _tiers;

  String _productId(SubscriptionTier tier, SubscriptionPeriod period) =>
      SubscriptionRegistry.instance.productIdFor(widget.subscriptionGroupId, tier.id, period);

  ValueNotifier<String?> _price(SubscriptionTier tier, SubscriptionPeriod period) =>
      SubscriptionProductPrices.instance.getNotifier(_productId(tier, period));

  ValueNotifier<int?> _trial(SubscriptionTier tier) =>
      SubscriptionTrials.instance.daysNotifier(_productId(tier, SubscriptionPeriod.monthly));

  /// Trial days for [tier], once Play has offered the trial and its monthly
  /// price is known (the price after the trial must be shown with it).
  int? _trialDaysFor(SubscriptionTier tier) =>
      _price(tier, SubscriptionPeriod.monthly).value == null ? null : _trial(tier).value;

  int? get _trialDays => _selectedTier == null ? null : _trialDaysFor(_selectedTier!);

  /// Play answered with no price for any size: billing isn't available on
  /// this phone (no Google account, or Play doesn't sell here), so a circle
  /// can't be bought, only joined.
  bool get _noPrices =>
      _pricesChecked &&
      !_tiers.any((t) =>
          _price(t, SubscriptionPeriod.monthly).value != null ||
          _price(t, SubscriptionPeriod.yearly).value != null);

  late final Listenable _offerChanges = Listenable.merge([
    for (final t in _tiers) ...[
      _price(t, SubscriptionPeriod.monthly),
      _price(t, SubscriptionPeriod.yearly),
      _trial(t),
    ],
  ]);

  @override
  void initState() {
    super.initState();
    _tiers = SubscriptionRegistry.instance.tiersForGroup(widget.subscriptionGroupId);
    _selectedTier = _tiers.isEmpty
        ? null
        : (_tiers.length > 1 ? _tiers[1] : _tiers[0]);
    PurchaseManager.instance.refreshAllPrices().whenComplete(() {
      if (mounted) {
        setState(() => _pricesChecked = true);
        _showSelectedCard();
      }
      Analytics.instance.capture('plan_size_viewed', {
        'trial': _trialDays != null,
        'entry': PurchaseEntry.label(onboarding: widget.controller != null),
        'prices_loaded': _tiers.any((t) => _price(t, SubscriptionPeriod.monthly).value != null),
      });
    });
    _recovered = CircleCheckout.whenRecovered(
      context,
      circleName: widget.circleName,
      controller: widget.controller,
    );
  }

  @override
  void dispose() {
    _recovered.cancel();
    // Dismissing Play's purchase sheet sends no event (see SubscribePage).
    for (final t in _tiers) {
      PurchaseManager.instance.clearPendingPurchase(_productId(t, SubscriptionPeriod.monthly));
    }
    super.dispose();
  }

  @override
  // Nothing the user typed here: recorded in session replay as it is,
  // unlike the rest of the app (see Analytics).
  Widget build(BuildContext context) => ReplayUnmask(child: _page(context));

  Widget _page(BuildContext context) {
    // No leaving while a payment is being verified: Play has taken it, and
    // leaving here used to report the trial as canceled.
    return ValueListenableBuilder<bool>(
      valueListenable: PurchaseManager.instance.verifying,
      builder: (_, verifying, child) => PopScope(canPop: !verifying, child: child!),
      // The sizes scroll above the bottom block rather than under it: with
      // the trial timeline it is tall enough to hide the chosen size on a
      // small phone.
      child: CLScaffold(
        appBar: CLAppBar(),
        body: Column(
          children: [
            Expanded(child: _buildBody()),
            SafeArea(
              top: false,
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  CLLayout.horizontalPadding,
                  0,
                  CLLayout.horizontalPadding,
                  12.px,
                ),
                child: _buildBottom(),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    return SingleChildScrollView(
      padding: EdgeInsets.only(
        left: CLLayout.horizontalPadding,
        right: CLLayout.horizontalPadding,
        top: 24.px,
        bottom: 24.px,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          OnboardingStepBar(
            current: OnboardingStep.members,
            includesProfile: widget.controller != null,
          ),
          SizedBox(height: 28.px),
          CLText.titleLarge(
            Localized.text('ox_login.capacity_selection_title'),
            colorToken: ColorToken.onSurface,
            isBold: true,
          ),
          SizedBox(height: 8.px),
          CLText.bodyMedium(
            Localized.text('ox_login.capacity_selection_desc'),
            colorToken: ColorToken.onSurfaceVariant,
            maxLines: null,
          ),
          SizedBox(height: 28.px),
          ListenableBuilder(
            listenable: _offerChanges,
            builder: (_, __) => _noPrices
                ? Opacity(opacity: 0.5, child: IgnorePointer(child: _buildCapacityOptions()))
                : _buildCapacityOptions(),
          ),
        ],
      ),
    );
  }

  static Color _colorForTier(SubscriptionTier t) {
    switch (t.id) {
      case SubscriptionTierIds.lovers:
        return const Color(0xFFFFE5F1);
      case SubscriptionTierIds.family:
        return const Color(0xFFE5F0FF);
      case SubscriptionTierIds.community:
        return const Color(0xFFF0E5FF);
      default:
        return const Color(0xFFE5E5E5);
    }
  }

  /// Once the bottom block has grown (trial timeline or no-Play notice), a
  /// small phone may have pushed the preselected size below it.
  void _showSelectedCard() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final card = _selectedCardKey.currentContext;
      if (card == null) return;
      Scrollable.ensureVisible(
        card,
        duration: const Duration(milliseconds: 250),
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      );
    });
  }

  Widget _buildCapacityOptions() {
    return Column(
      children: [
        for (int i = 0; i < _tiers.length; i++) ...[
          if (i > 0) SizedBox(height: 14.px),
          KeyedSubtree(
            key: _tiers[i].id == _selectedTier?.id ? _selectedCardKey : null,
            child: _buildCapacityOption(
              tier: _tiers[i],
              isPopular: _tiers[i].id == SubscriptionTierIds.family,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildCapacityOption({
    required SubscriptionTier tier,
    bool isPopular = false,
  }) {
    final isSelected = _selectedTier?.id == tier.id;
    String title;
    String desc;
    switch (tier.id) {
      case SubscriptionTierIds.lovers:
        title = Localized.text('ox_login.capacity_2_members');
        desc = Localized.text('ox_login.capacity_2_members_desc');
        break;
      case SubscriptionTierIds.family:
        title = Localized.text('ox_login.capacity_6_members');
        desc = Localized.text('ox_login.capacity_6_members_desc');
        break;
      case SubscriptionTierIds.community:
        title = Localized.text('ox_login.capacity_50_members');
        desc = Localized.text('ox_login.capacity_50_members_desc');
        break;
      default:
        title = '';
        desc = '';
    }

    return Stack(
      clipBehavior: Clip.none,
      children: [
        GestureDetector(
          onTap: _isProcessing ? null : () => setState(() => _selectedTier = tier),
          child: Container(
            padding: EdgeInsets.symmetric(horizontal: 18.px, vertical: 18.px),
            decoration: BoxDecoration(
              color: ColorToken.cardContainer.of(context),
              borderRadius: BorderRadius.circular(24.px),
              border: Border.all(
                color: isSelected
                    ? ColorToken.xChat.of(context)
                    : ColorToken.onSurfaceVariant.of(context).withValues(alpha: 0.2),
                width: isSelected ? 2 : 1,
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 44.px,
                  height: 44.px,
                  decoration: BoxDecoration(
                    color: _colorForTier(tier),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.people_rounded,
                    color: ColorToken.xChat.of(context),
                    size: 24.px,
                  ),
                ),
                SizedBox(width: 14.px),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      CLText.titleMedium(
                        title,
                        colorToken: ColorToken.onSurface,
                        isBold: true,
                      ),
                      SizedBox(height: 4.px),
                      CLText.bodySmall(
                        desc,
                        colorToken: ColorToken.onSurfaceVariant,
                        maxLines: null,
                      ),
                    ],
                  ),
                ),

              ],
            ),
          ),
        ),
        if (isPopular)
          Positioned(
            top: -10.px,
            right: 18.px,
            child: Container(
              padding: EdgeInsets.symmetric(horizontal: 8.px, vertical: 2.px),
              decoration: BoxDecoration(
                color: ColorToken.xChat.of(context),
                borderRadius: BorderRadius.circular(6.px),
              ),
              child: CLText.labelSmall(
                Localized.text('ox_login.most_popular'),
                customColor: Colors.white,
                isBold: true,
              ),
            ),
          ),
      ],
    );
  }

  /// The way in for someone who was invited: they join a circle somebody
  /// else pays for, so they must not be stopped at the price.
  Widget _buildInviteLink() {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        Analytics.instance.capture('have_invite_tapped', {'from': 'plan_size'});
        OXNavigator.pushPage(
          context,
          (context) => const FindPeoplePage(joinCircleMode: true),
        );
      },
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: 12.px),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.link_rounded, size: 18.px, color: ColorToken.xChat.of(context)),
            SizedBox(width: 6.px),
            CLText.bodyMedium(
              Localized.text('ox_login.have_invite_join_circle'),
              colorToken: ColorToken.xChat,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBottom() {
    return ListenableBuilder(
      listenable: _offerChanges,
      builder: (_, __) {
        if (_noPrices || _retrying) return _buildPlayUnavailable();
        final trialDays = _trialDays;
        final monthlyPrice = _selectedTier == null ? null : _price(_selectedTier!, SubscriptionPeriod.monthly).value;
        // A new account had the invite link on the circle-name page, right
        // after its name; others still get it here.
        final showInvite = widget.controller == null;
        return Padding(
          padding: EdgeInsets.only(bottom: trialDays != null ? 0 : 16.px),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (showInvite) ...[
                _buildInviteLink(),
                SizedBox(height: 4.px),
              ] else
                SizedBox(height: 8.px),
              if (trialDays != null && monthlyPrice != null) ...[
                // A trial must say how long it lasts, what it costs after,
                // how often, and how to avoid being charged, before it
                // starts; the charge as visible as the free part.
                _buildTrialTimeline(trialDays, monthlyPrice),
                SizedBox(height: 8.px),
                CircleCheckout.termsLinks(context),
                SizedBox(height: 12.px),
                CLButton.filled(
                  text: _isProcessing
                      ? Localized.text('ox_usercenter.processing')
                      : Localized.text('ox_login.start_free_trial_short'),
                  onTap: _isProcessing || _selectedTier == null ? null : _startTrial,
                  expanded: true,
                  height: 50.px,
                ),
                CLButton.text(
                  text: Localized.text('ox_login.pay_yearly_instead'),
                  color: ColorToken.xChat.of(context),
                  expanded: true,
                  onTap: _isProcessing ? null : () => _onContinue(period: SubscriptionPeriod.yearly),
                ),
              ] else
                CLButton.filled(
                  onTap: _selectedTier != null ? _onContinue : null,
                  expanded: true,
                  height: 50.px,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      CLText.titleMedium(
                        Localized.text('ox_login.connect'),
                        customColor: Colors.white,
                      ),
                      SizedBox(width: 8.px),
                      Icon(
                        Icons.arrow_forward,
                        color: Colors.white,
                        size: 20.px,
                      ),
                    ],
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  /// "Free trial enabled", then two rows: today free, and the date the
  /// chosen size is first charged with its monthly price.
  Widget _buildTrialTimeline(int days, String monthlyPrice) {
    final accent = ColorToken.xChat.of(context);
    final rail = ColorToken.onSurfaceVariant.of(context).withValues(alpha: 0.3);
    final date = MaterialLocalizations.of(context)
        .formatShortMonthDay(DateTime.now().add(Duration(days: days)));

    Widget row({required bool today, required String when, required String what, required String amount}) {
      return IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: 16.px,
              child: Column(
                children: [
                  SizedBox(height: 4.px),
                  Container(
                    width: 12.px,
                    height: 12.px,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: today ? accent : null,
                      border: today ? null : Border.all(color: accent, width: 2),
                    ),
                  ),
                  if (today) Expanded(child: Container(width: 2, color: rail)),
                ],
              ),
            ),
            SizedBox(width: 10.px),
            Expanded(
              child: Padding(
                padding: EdgeInsets.only(bottom: today ? 12.px : 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    CLText.bodyMedium(when, colorToken: ColorToken.onSurface, isBold: true),
                    SizedBox(height: 2.px),
                    CLText.bodySmall(what, colorToken: ColorToken.onSurfaceVariant, maxLines: null),
                  ],
                ),
              ),
            ),
            SizedBox(width: 8.px),
            CLText.bodyMedium(amount, colorToken: ColorToken.onSurface, isBold: true),
          ],
        ),
      );
    }

    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(16.px, 14.px, 16.px, 12.px),
      decoration: BoxDecoration(
        color: ColorToken.cardContainer.of(context),
        borderRadius: BorderRadius.circular(18.px),
        border: Border.all(color: ColorToken.onSurfaceVariant.of(context).withValues(alpha: 0.15)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Container(
                width: 24.px,
                height: 24.px,
                decoration: BoxDecoration(color: accent, shape: BoxShape.circle),
                child: Icon(Icons.check_rounded, color: Colors.white, size: 16.px),
              ),
              SizedBox(width: 10.px),
              Expanded(
                child: CLText.titleSmall(
                  Localized.text('ox_login.trial_enabled'),
                  colorToken: ColorToken.onSurface,
                  isBold: true,
                ),
              ),
            ],
          ),
          SizedBox(height: 12.px),
          row(
            today: true,
            when: Localized.text('ox_login.trial_today'),
            what: Localized.text('ox_login.trial_days_full_access').replaceAll('{days}', '$days'),
            amount: zeroPriceLike(monthlyPrice),
          ),
          row(
            today: false,
            when: date,
            what: Localized.text('ox_login.trial_first_payment_monthly'),
            amount: '$monthlyPrice${Localized.text('ox_login.per_month')}',
          ),
          SizedBox(height: 10.px),
          CLText.bodySmall(
            Localized.text('ox_login.trial_cancel_before').replaceAll('{date}', date),
            colorToken: ColorToken.onSurfaceVariant,
            maxLines: null,
          ),
        ],
      ),
    );
  }

  /// Play has no prices for this phone: say so, and offer the invite, which
  /// costs nothing. "Try again" asks Play once more.
  Widget _buildPlayUnavailable() {
    final accent = ColorToken.xChat.of(context);
    return Padding(
      padding: EdgeInsets.only(top: 8.px, bottom: 8.px),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: double.infinity,
            padding: EdgeInsets.all(16.px),
            decoration: BoxDecoration(
              color: ColorToken.cardContainer.of(context),
              borderRadius: BorderRadius.circular(18.px),
              border: Border.all(color: Colors.orange.withValues(alpha: 0.45)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 36.px,
                  height: 36.px,
                  decoration: BoxDecoration(color: Colors.orange.withValues(alpha: 0.18), shape: BoxShape.circle),
                  child: Icon(Icons.credit_card_off_rounded, color: Colors.orange.shade800, size: 20.px),
                ),
                SizedBox(width: 12.px),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      CLText.titleSmall(
                        Localized.text('ox_login.play_unavailable_title'),
                        colorToken: ColorToken.onSurface,
                        isBold: true,
                        maxLines: null,
                      ),
                      SizedBox(height: 4.px),
                      CLText.bodySmall(
                        Localized.text('ox_login.play_unavailable_desc'),
                        colorToken: ColorToken.onSurfaceVariant,
                        maxLines: null,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          SizedBox(height: 14.px),
          CLButton.filled(
            text: Localized.text('ox_login.join_with_invite'),
            expanded: true,
            height: 50.px,
            onTap: () {
              Analytics.instance.capture('have_invite_tapped', {'from': 'no_play'});
              OXNavigator.pushPage(
                context,
                (context) => const FindPeoplePage(joinCircleMode: true),
              );
            },
          ),
          CLButton.text(
            text: _retrying ? Localized.text('ox_usercenter.processing') : Localized.text('ox_login.try_again'),
            color: accent,
            expanded: true,
            onTap: _retrying ? null : _retryPrices,
          ),
        ],
      ),
    );
  }

  void _retryPrices() {
    setState(() => _retrying = true);
    Analytics.instance.capture('play_prices_retry');
    PurchaseManager.instance.refreshAllPrices().whenComplete(() {
      if (mounted) setState(() => _retrying = false);
    });
  }

  Future<void> _startTrial() async {
    final tier = _selectedTier;
    if (tier == null) return;
    Analytics.instance.capture('plan_size_chosen', {
      'members': tier.maxUsers,
      'trial': true,
      'entry': PurchaseEntry.label(onboarding: widget.controller != null),
    });
    setState(() => _isProcessing = true);
    final bought = await CircleCheckout.buy(
      context,
      groupId: widget.subscriptionGroupId,
      tier: tier,
      period: SubscriptionPeriod.monthly,
      circleName: widget.circleName,
      useTrial: true,
      from: 'plan_size',
      controller: widget.controller,
    );
    if (!bought && mounted) setState(() => _isProcessing = false);
  }

  void _onContinue({SubscriptionPeriod period = SubscriptionPeriod.monthly}) {
    if (_selectedTier == null) return;
    Analytics.instance.capture('plan_size_chosen', {
      'members': _selectedTier!.maxUsers,
      'trial': false,
      'entry': PurchaseEntry.label(onboarding: widget.controller != null),
    });
    OXNavigator.pushPage(
      context,
      (context) => SubscribePage(
        subscriptionGroupId: widget.subscriptionGroupId,
        selectedTier: _selectedTier!,
        circleName: widget.circleName,
        controller: widget.controller,
        initialPeriod: period,
      ),
    );
  }
}
