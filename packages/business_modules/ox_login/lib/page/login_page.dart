import 'package:ox_common/analytics/analytics.dart';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ox_common/component.dart';
// ox_common
import 'package:ox_common/navigator/navigator.dart';
import 'package:ox_common/utils/adapt.dart';
import 'package:ox_common/utils/widget_tool.dart';
import 'package:ox_common/widgets/common_toast.dart';
import 'package:ox_common/login/login_manager.dart';
import 'package:ox_localizable/ox_localizable.dart';
import 'package:ox_module_service/ox_module_service.dart';
// ox_login
import 'package:ox_login/component/welcome_terminal.dart';
import 'package:ox_login/page/account_key_login_page.dart';
import 'package:ox_login/page/apple_password_page.dart';
import 'package:ox_login/page/profile_setup_page.dart';
import 'package:ox_login/utils/apple_nostr_login_helper.dart';

/// Set to true to show "Sign in with Apple" on iOS again.
const bool kEnableAppleLogin = false;

class LoginPage extends StatefulWidget {
  const LoginPage();

  @override
  _LoginPageState createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  /// Near-black with a trace of green, as in the store video.
  static const Color _background = Color(0xFF060808);

  @override
  // Nothing the user typed here: recorded in session replay as it is,
  // unlike the rest of the app (see Analytics).
  Widget build(BuildContext context) => ReplayUnmask(child: _page(context));

  Widget _page(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: CLScaffold(
        body: Container(
          color: _background,
          child: _body(),
        ),
      ),
    );
  }

  Widget _body() {
    return Column(
      children: <Widget>[
        const Expanded(child: WelcomeTerminal(background: _background)),
        SizedBox(height: 22.py),
        SafeArea(
          top: false,
          child: Column(
          children: [
            // Primary: Get Started (all platforms)
            _buildQuickStartButton().setPaddingOnly(bottom: 6.px),
            // iOS only: Sign in with Apple below Get Started (gated by kEnableAppleLogin)
            if (Platform.isIOS && kEnableAppleLogin)
              _buildAppleLoginButton().setPaddingOnly(bottom: 8.px),
            // Secondary button: For existing Nostr users
            _buildExistingAccountButton().setPaddingOnly(bottom: 8.px),
            // Privacy policy and terms links
            _buildPrivacyAndTermsLinks().setPaddingOnly(bottom: 12.px),
          ],
          ).setPadding(EdgeInsets.symmetric(horizontal: 24.px)),
        ),
        SizedBox(height: 12.py,),
      ],
    );
  }

  /// Primary action: Quick start for new users
  Widget _buildQuickStartButton() => CLButton.filled(
    onTap: _quickStart,
    height: 54.px,
    expanded: true,
    text: Localized.text('ox_login.get_started'),
  );

  /// Sign in with Apple (iOS): fully transparent, white outline (same size/radius as Get Started).
  Widget _buildAppleLoginButton() {
    final white = Colors.white;
    // Same height as Get Started (48.py)
    final buttonHeight = 54.py;
    // Match Get Started: Cupertino large = 12, Material stadium = half height
    final radius = Platform.isIOS ? 12.0 : 24.0;
    final borderRadius = BorderRadius.circular(radius.px);
    return SizedBox(
      height: buttonHeight,
      width: double.infinity,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: _appleLogin,
          borderRadius: borderRadius,
          child: Container(
            height: buttonHeight,
            width: double.infinity,
            decoration: BoxDecoration(
              color: Colors.transparent,
              border: Border.all(color: white, width: 1),
              borderRadius: borderRadius,
            ),
            alignment: Alignment.center,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.apple, color: white, size: 22.px),
                SizedBox(width: 10.px),
                Text(
                  Localized.text('ox_login.sign_in_with_apple'),
                  style: TextStyle(
                    color: white,
                    fontSize: 17.px,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Secondary action: For users with existing Nostr account
  Widget _buildExistingAccountButton() => CLButton.text(
    onTap: _login,
    height: 48.py,
    expanded: true,
    color: ColorToken.white.of(context),
    text: Localized.text('ox_login.have_account'),
  );

  /// Privacy policy and terms of service links
  Widget _buildPrivacyAndTermsLinks() {
    final linkColor = ColorToken.white.of(context).withOpacity(0.7);
    final privacyPolicyText = Localized.text('ox_login.privacy_policy');
    final termsOfServiceText = Localized.text('ox_login.terms_of_service');
    final agreeText = Localized.text('ox_login.agree_to_terms');
    
    // Parse the agree text and replace placeholders with actual links
    final privacyPlaceholder = '{privacy_policy}';
    final termsPlaceholder = '{terms_of_service}';
    
    final List<TextSpan> spans = [];
    int startIndex = 0;
    
    // Find privacy policy placeholder
    final privacyIndex = agreeText.indexOf(privacyPlaceholder);
    if (privacyIndex != -1) {
      // Add text before privacy policy
      if (privacyIndex > startIndex) {
        spans.add(TextSpan(
          text: agreeText.substring(startIndex, privacyIndex),
          style: TextStyle(color: linkColor, fontSize: 12.px),
        ));
      }
      // Add clickable privacy policy link
      spans.add(TextSpan(
        text: privacyPolicyText,
        style: TextStyle(
          color: linkColor,
          fontSize: 12.px,
          decoration: TextDecoration.underline,
        ),
        recognizer: TapGestureRecognizer()..onTap = _openPrivacyPolicy,
      ));
      startIndex = privacyIndex + privacyPlaceholder.length;
    }
    
    // Find terms of service placeholder
    final termsIndex = agreeText.indexOf(termsPlaceholder, startIndex);
    if (termsIndex != -1) {
      // Add text between privacy and terms
      if (termsIndex > startIndex) {
        spans.add(TextSpan(
          text: agreeText.substring(startIndex, termsIndex),
          style: TextStyle(color: linkColor, fontSize: 12.px),
        ));
      }
      // Add clickable terms of service link
      spans.add(TextSpan(
        text: termsOfServiceText,
        style: TextStyle(
          color: linkColor,
          fontSize: 12.px,
          decoration: TextDecoration.underline,
        ),
        recognizer: TapGestureRecognizer()..onTap = _openTermsOfService,
      ));
      startIndex = termsIndex + termsPlaceholder.length;
    }
    
    // Add remaining text
    if (startIndex < agreeText.length) {
      spans.add(TextSpan(
        text: agreeText.substring(startIndex),
        style: TextStyle(color: linkColor, fontSize: 12.px),
      ));
    }
    
    // If no placeholders found, show plain text
    if (spans.isEmpty) {
      spans.add(TextSpan(
        text: agreeText,
        style: TextStyle(color: linkColor, fontSize: 12.px),
      ));
    }
    
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: 32.px),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Checkbox (always checked)
          Padding(
            padding: EdgeInsets.only(top: 2.px),
            child: CLCheckbox(
              value: true,
              onChanged: null, // Disabled, always checked
              size: 32.px,
            ),
          ),
          SizedBox(width: 8.px),
          // Agreement text
          Expanded(
            child: RichText(
              textAlign: TextAlign.left,
              text: TextSpan(children: spans),
            ),
          ),
        ],
      ),
    );
  }

  // ========== Event Handlers ==========

  void _quickStart() {
    Analytics.instance.capture('onboarding_started');
    OXNavigator.pushPage(context, (context) => const ProfileSetupPage());
  }

  void _login() {
    Analytics.instance.capture('sign_in_opened', {'method': 'key'});
    OXNavigator.pushPage(context, (context) => AccountKeyLoginPage());
  }

  Future<void> _appleLogin() async {
    // If already logged in (e.g. no circle), logout first so new Apple login uses a clean state and avoids Isar/account mix.
    if (LoginManager.instance.currentState.account != null) {
      await LoginManager.instance.logoutAccount();
      if (!mounted) return;
    }
    final credential = await AppleNostrLoginHelper.signInWithApple();
    if (!mounted) return;
    if (credential == null) return;
    final sub = AppleNostrLoginHelper.parseSubFromAppleIdentityToken(credential.identityToken);
    if (sub == null || sub.isEmpty) {
      CommonToast.instance.show(context, 'Invalid Apple credential');
      return;
    }
    // Push ApplePasswordPage (full page) to collect recovery password
    final password = await Navigator.push<String>(
      context,
      MaterialPageRoute(builder: (ctx) => ApplePasswordPage()),
    );
    if (!mounted) return;
    if (password == null) return;
    try {
      final keychain = AppleNostrLoginHelper.generateKeychainFromApple(sub, password);
      if (!mounted) return;
      OXNavigator.pushPage(
        context,
        (context) => ProfileSetupPage(
          initialKeychain: keychain,
          initialFirstName: credential.givenName,
          initialLastName: credential.familyName,
        ),
      );
    } catch (e) {
      if (mounted) CommonToast.instance.show(context, 'Failed to derive key: $e');
    }
  }

  void _openPrivacyPolicy() {
    try {
      OXModuleService.invoke('ox_common', 'gotoWebView', [
        context,
        'https://0xchat.com/protocols/xchat-privacy-policy.html',
        null,
        null,
        null,
        null
      ]);
    } catch (e) {
      CommonToast.instance.show(context, 'Failed to open privacy policy: $e');
    }
  }

  void _openTermsOfService() {
    try {
      OXModuleService.invoke('ox_common', 'gotoWebView', [
        context,
        'https://0xchat.com/protocols/xchat-terms-of-use.html',
        null,
        null,
        null,
        null
      ]);
    } catch (e) {
      CommonToast.instance.show(context, 'Failed to open terms of service: $e');
    }
  }
}
