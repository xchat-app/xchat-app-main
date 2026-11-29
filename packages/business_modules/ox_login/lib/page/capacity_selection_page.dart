import 'package:ox_common/analytics/analytics.dart';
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
/// starts: monthly or yearly (monthly first: since 55 both have the trial,
/// and a month's price is the easier thing to agree to after it), the line
/// above the button says what the chosen size costs once the trial ends, and
/// the button starts the trial. Without a trial for the chosen period it is a
/// step before [SubscribePage], which shows the prices.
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

  SubscriptionPeriod _chosenPeriod = SubscriptionPeriod.monthly;
  bool _periodTouched = false;

  late List<SubscriptionTier> _tiers;

  String _productId(SubscriptionTier tier, SubscriptionPeriod period) =>
      SubscriptionRegistry.instance.productIdFor(widget.subscriptionGroupId, tier.id, period);

  ValueNotifier<String?> _price(SubscriptionTier tier, SubscriptionPeriod period) =>
      SubscriptionProductPrices.instance.getNotifier(_productId(tier, period));

  ValueNotifier<int?> _trial(SubscriptionTier tier, SubscriptionPeriod period) =>
      SubscriptionTrials.instance.daysNotifier(_productId(tier, period));

  /// Trial days for [tier] on [period], once Play has offered the trial and
  /// the price after it is known (it must be shown with the trial).
  int? _trialDaysFor(SubscriptionTier tier, SubscriptionPeriod period) =>
      _price(tier, period).value == null ? null : _trial(tier, period).value;

  /// Monthly unless chosen otherwise, or when only the yearly plan has a
  /// trial for this account (Play may still be offering 54's trial only).
  SubscriptionPeriod get _period {
    final tier = _selectedTier;
    if (_periodTouched || tier == null) return _chosenPeriod;
    if (_trialDaysFor(tier, SubscriptionPeriod.monthly) == null &&
        _trialDaysFor(tier, SubscriptionPeriod.yearly) != null) {
      return SubscriptionPeriod.yearly;
    }
    return _chosenPeriod;
  }

  int? get _trialDays => _selectedTier == null ? null : _trialDaysFor(_selectedTier!, _period);

  bool get _anyTrial =>
      _selectedTier != null &&
      SubscriptionPeriod.values.any((p) => _trialDaysFor(_selectedTier!, p) != null);

  /// Yearly savings against twelve monthly payments, or null until both
  /// prices are known.
  int? _yearlySavingsPercent(SubscriptionTier tier) {
    final prices = SubscriptionProductPrices.instance;
    final monthly = prices.getRawPrice(_productId(tier, SubscriptionPeriod.monthly));
    final yearly = prices.getRawPrice(_productId(tier, SubscriptionPeriod.yearly));
    if (monthly == null || yearly == null || monthly <= 0) return null;
    return ((12 * monthly - yearly) / (12 * monthly) * 100).clamp(0.0, 100.0).round();
  }

  late final Listenable _offerChanges = Listenable.merge([
    for (final t in _tiers)
      for (final p in SubscriptionPeriod.values) ...[_price(t, p), _trial(t, p)],
  ]);

  @override
  void initState() {
    super.initState();
    _tiers = SubscriptionRegistry.instance.tiersForGroup(widget.subscriptionGroupId);
    _selectedTier = _tiers.isEmpty
        ? null
        : (_tiers.length > 1 ? _tiers[1] : _tiers[0]);
    PurchaseManager.instance.refreshAllPrices().whenComplete(() {
      final tier = _selectedTier;
      Analytics.instance.capture('plan_size_viewed', {
        'trial': _trialDays != null,
        'monthly_trial': tier != null && _trialDaysFor(tier, SubscriptionPeriod.monthly) != null,
        'prices_loaded': _tiers.any((t) => _price(t, SubscriptionPeriod.monthly).value != null),
      });
    });
  }

  @override
  void dispose() {
    // Dismissing Play's purchase sheet sends no event (see SubscribePage).
    for (final t in _tiers) {
      for (final p in SubscriptionPeriod.values) {
        PurchaseManager.instance.clearPendingPurchase(_productId(t, p));
      }
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Play has taken the payment and the circle is being set up: leaving now
    // would lose the result (54 showed a real trial as canceled that way).
    return ValueListenableBuilder<bool>(
      valueListenable: PurchaseManager.instance.verifying,
      builder: (_, verifying, child) => PopScope(canPop: !verifying, child: child!),
      child: CLScaffold(
        appBar: CLAppBar(),
        body: _buildBody(),
        bottomWidget: _buildBottom(),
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
            builder: (_, __) => _buildCapacityOptions(),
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

  Widget _buildCapacityOptions() {
    return Column(
      children: [
        for (int i = 0; i < _tiers.length; i++) ...[
          if (i > 0) SizedBox(height: 14.px),
          _buildCapacityOption(
            tier: _tiers[i],
            isPopular: _tiers[i].id == SubscriptionTierIds.family,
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
        final trialDays = _trialDays;
        final period = _period;
        final price = _selectedTier == null ? null : _price(_selectedTier!, period).value;
        return Padding(
          padding: EdgeInsets.only(bottom: 16.px),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _buildInviteLink(),
              SizedBox(height: 4.px),
              if (_anyTrial) ...[
                _buildPeriodSwitch(),
                SizedBox(height: 12.px),
              ],
              if (trialDays != null && price != null) ...[
                // A trial must say how long it lasts, what it costs after,
                // and how to avoid being charged, before it starts.
                CLText.bodySmall(
                  Localized.text(period == SubscriptionPeriod.monthly
                          ? 'ox_login.trial_then_price_monthly'
                          : 'ox_login.trial_then_price')
                      .replaceAll('{days}', '$trialDays')
                      .replaceAll('{price}', price),
                  colorToken: ColorToken.onSurface,
                  textAlign: TextAlign.center,
                  maxLines: null,
                ),
                SizedBox(height: 4.px),
                CircleCheckout.termsLinks(context),
                SizedBox(height: 12.px),
                CLButton.filled(
                  text: _isProcessing
                      ? Localized.text('ox_usercenter.processing')
                      : Localized.text('ox_login.start_free_trial').replaceAll('{days}', '$trialDays'),
                  onTap: _isProcessing || _selectedTier == null ? null : _startTrial,
                  expanded: true,
                  height: 50.px,
                ),
              ] else
                CLButton.filled(
                  onTap: _selectedTier != null ? () => _onContinue(period: period) : null,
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

  /// Monthly | Yearly (save n%), each with its trial when Play offers one.
  Widget _buildPeriodSwitch() {
    final tier = _selectedTier!;
    final percent = _yearlySavingsPercent(tier);
    Widget option(SubscriptionPeriod p, String label) {
      final selected = _period == p;
      return Expanded(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _isProcessing
              ? null
              : () => setState(() {
                    _chosenPeriod = p;
                    _periodTouched = true;
                  }),
          child: Container(
            height: 44.px,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: selected ? ColorToken.xChat.of(context) : Colors.transparent,
              borderRadius: BorderRadius.circular(12.px),
            ),
            child: CLText.labelLarge(
              label,
              customColor: selected ? Colors.white : ColorToken.onSurface.of(context),
              isBold: selected,
              maxLines: 1,
            ),
          ),
        ),
      );
    }

    return Container(
      padding: EdgeInsets.all(4.px),
      decoration: BoxDecoration(
        color: ColorToken.cardContainer.of(context),
        borderRadius: BorderRadius.circular(16.px),
      ),
      child: Row(
        children: [
          option(SubscriptionPeriod.monthly, Localized.text('ox_login.monthly')),
          option(
            SubscriptionPeriod.yearly,
            percent == null || percent <= 0
                ? Localized.text('ox_login.yearly')
                : '${Localized.text('ox_login.yearly')} · '
                    '${Localized.text('ox_login.save_percent').replaceAll('{percent}', '$percent')}',
          ),
        ],
      ),
    );
  }

  Future<void> _startTrial() async {
    final tier = _selectedTier;
    if (tier == null) return;
    final period = _period;
    Analytics.instance.capture('plan_size_chosen', {'members': tier.maxUsers, 'trial': true, 'period': period.name});
    setState(() => _isProcessing = true);
    final bought = await CircleCheckout.buy(
      context,
      groupId: widget.subscriptionGroupId,
      tier: tier,
      period: period,
      circleName: widget.circleName,
      useTrial: true,
      from: 'plan_size',
      controller: widget.controller,
    );
    if (!bought && mounted) setState(() => _isProcessing = false);
  }

  void _onContinue({SubscriptionPeriod period = SubscriptionPeriod.yearly}) {
    if (_selectedTier == null) return;
    Analytics.instance.capture('plan_size_chosen', {'members': _selectedTier!.maxUsers, 'trial': false, 'period': period.name});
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
