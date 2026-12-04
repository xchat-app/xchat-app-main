import 'package:flutter/material.dart';
import 'package:ox_chat/page/session/find_people_page.dart';
import 'package:ox_common/analytics/analytics.dart';
import 'package:ox_common/component.dart';
import 'package:ox_common/navigator/navigator.dart';
import 'package:ox_common/utils/adapt.dart';
import 'package:ox_localizable/ox_localizable.dart';

import '../component/onboarding_step_bar.dart';
import '../controller/onboarding_controller.dart';
import 'circle_name_page.dart';

/// Right after a new account types its name: start a circle of its own (and
/// pay for it), or join one somebody already made, with their invite (free).
///
/// People who were invited used to name a circle and pick its size before
/// they found "Have an invite?" at the bottom of the plan-size page, though
/// their circle already existed.
class StartOrJoinPage extends StatelessWidget {
  const StartOrJoinPage({super.key, required this.controller});

  final OnboardingController controller;

  @override
  Widget build(BuildContext context) {
    final name = controller.fullName;
    return CLScaffold(
      appBar: CLAppBar(),
      body: ListView(
        padding: EdgeInsets.symmetric(
          vertical: 24.px,
          horizontal: CLLayout.horizontalPadding,
        ),
        children: [
          const OnboardingStepBar(current: OnboardingStep.profile),
          SizedBox(height: 28.px),
          CLText.titleLarge(
            Localized.text('ox_login.start_or_join_title').replaceAll('{name}', name),
            colorToken: ColorToken.onSurface,
            isBold: true,
            maxLines: null,
          ),
          SizedBox(height: 8.px),
          CLText.bodyMedium(
            Localized.text('ox_login.start_or_join_desc'),
            colorToken: ColorToken.onSurfaceVariant,
            maxLines: null,
          ),
          SizedBox(height: 28.px),
          _option(
            context,
            icon: Icons.group_add_rounded,
            title: Localized.text('ox_login.start_own_circle'),
            desc: Localized.text('ox_login.start_own_circle_desc'),
            highlighted: true,
            onTap: () {
              Analytics.instance.capture('onboarding_start_choice', {'choice': 'own'});
              OXNavigator.pushPage(context, (context) => CircleNamePage(controller: controller));
            },
          ),
          SizedBox(height: 14.px),
          _option(
            context,
            icon: Icons.qr_code_scanner_rounded,
            title: Localized.text('ox_login.i_have_an_invite'),
            desc: Localized.text('ox_login.have_invite_desc'),
            onTap: () {
              Analytics.instance.capture('onboarding_start_choice', {'choice': 'invite'});
              Analytics.instance.capture('have_invite_tapped', {'from': 'start'});
              OXNavigator.pushPage(context, (context) => const FindPeoplePage(joinCircleMode: true));
            },
          ),
        ],
      ),
    );
  }

  Widget _option(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String desc,
    required VoidCallback onTap,
    bool highlighted = false,
  }) {
    final accent = ColorToken.xChat.of(context);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(24.px),
        child: Container(
          padding: EdgeInsets.symmetric(horizontal: 16.px, vertical: 18.px),
          decoration: BoxDecoration(
            color: ColorToken.cardContainer.of(context),
            borderRadius: BorderRadius.circular(24.px),
            border: Border.all(
              color: highlighted
                  ? accent
                  : ColorToken.onSurfaceVariant.of(context).withValues(alpha: 0.2),
              width: highlighted ? 2 : 1,
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 48.px,
                height: 48.px,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.14),
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, color: accent, size: 24.px),
              ),
              SizedBox(width: 14.px),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    CLText.titleMedium(title, colorToken: ColorToken.onSurface, isBold: true, maxLines: null),
                    SizedBox(height: 4.px),
                    CLText.bodySmall(desc, colorToken: ColorToken.onSurfaceVariant, maxLines: null),
                  ],
                ),
              ),
              SizedBox(width: 8.px),
              Icon(
                Directionality.of(context) == TextDirection.rtl
                    ? Icons.chevron_left_rounded
                    : Icons.chevron_right_rounded,
                color: ColorToken.onSurfaceVariant.of(context),
                size: 22.px,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
