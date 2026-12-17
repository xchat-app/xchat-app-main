import 'package:flutter/material.dart';
import 'package:ox_chat/page/session/find_people_page.dart';
import 'package:ox_common/analytics/analytics.dart';
import 'package:ox_common/component.dart';
import 'package:ox_common/navigator/navigator.dart';
import 'package:ox_common/purchase/purchase_manager.dart';
import 'package:ox_common/utils/adapt.dart';
import 'package:ox_localizable/ox_localizable.dart';

/// Shown in place of the buy button when Play has no prices for this phone
/// (Play doesn't sell in this country, no Google account, Play broken): a
/// circle can't be bought here, so say so and offer the invite, which costs
/// nothing. "Try again" asks Play once more; the page shows its prices again
/// if they come.
class PlayUnavailableNotice extends StatefulWidget {
  const PlayUnavailableNotice({super.key, required this.page});

  /// Which page shows it, for usage stats: `plan_size` or `paywall`.
  final String page;

  @override
  State<PlayUnavailableNotice> createState() => _PlayUnavailableNoticeState();
}

class _PlayUnavailableNoticeState extends State<PlayUnavailableNotice> {
  /// "Try again" asked Play for the prices once more and it hasn't answered.
  bool _retrying = false;

  @override
  Widget build(BuildContext context) {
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
              Analytics.instance.capture('have_invite_tapped', {'from': 'no_play', 'page': widget.page});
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
    PurchaseManager.instance.refreshAllPrices().whenComplete(() {
      Analytics.instance.capture('play_prices_retry', {
        'page': widget.page,
        // Why there are still no prices, if there aren't (see
        // PurchaseManager.lastPricesError).
        if (PurchaseManager.instance.lastPricesError != null)
          'prices_error': PurchaseManager.instance.lastPricesError!,
      });
      if (mounted) setState(() => _retrying = false);
    });
  }
}
