import 'package:flutter/material.dart';
import 'package:nostr_core_dart/nostr.dart' show CoreMethodChannel;
// SignerConfigs is not exported by nostr_core_dart (packages/nostr-dart, a
// submodule shared with 0xchat); exporting it is a change to that repo.
// ignore: implementation_imports
import 'package:nostr_core_dart/src/signer/signer_config.dart';
import 'package:ox_common/analytics/analytics.dart';
import 'package:ox_common/component.dart';
import 'package:ox_common/login/login_manager.dart';
import 'package:ox_common/utils/adapt.dart';
import 'package:ox_common/widgets/common_image.dart';
import 'package:ox_common/widgets/common_toast.dart';
import 'package:ox_localizable/ox_localizable.dart';

/// Signing in with a Nostr signer app installed on the phone (NIP-55, e.g.
/// Amber). It used to sit on the welcome screen; few people used it there, so
/// it now lives with the other ways of signing in to an existing account.
mixin SignerLogin<T extends StatefulWidget> on State<T> {
  /// Signs in with an installed Nostr signer app (Amber and the like).
  void showSignerSelectionDialog() async {
    Analytics.instance.capture('sign_in_opened', {'method': 'signer'});
    // Check which signers are installed
    final availableSigners = await _getAvailableSigners();
    
    if (availableSigners.isEmpty) {
      // No signers installed, show error message
      if (mounted) {
        CommonToast.instance.show(context, Localized.text('ox_login.no_signer_installed'));
      }
      return;
    }
    
    // Check if we should use the last used signer
    final lastSigner = await _getLastUsedSigner();
    if (lastSigner != null) {
      final lastSignerAvailable = availableSigners.any((signer) => signer['key'] == lastSigner);
      if (lastSignerAvailable) {
        // Last used signer is still available, use it directly
        _loginWithSelectedSigner(lastSigner);
        return;
      }
    }
    
    if (availableSigners.length == 1) {
      // Only one signer installed, use it directly
      final signer = availableSigners.first;
      _loginWithSelectedSigner(signer['key']!);
      return;
    }
    
    // Multiple signers available, show selection dialog
    if (!mounted) return;
    showDialog(
      context: context,
      builder: (BuildContext context) {
        return AlertDialog(
          title: Text(Localized.text('ox_login.select_signer')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: availableSigners.map((signer) {
              return Column(
                children: [
                  _buildSignerOption(signer['key']!, signer['displayName']!, signer['packageName']!, signer['icon']!),
                  if (signer != availableSigners.last) SizedBox(height: 12.px),
                ],
              );
            }).toList(),
          ),
        );
      },
    );
  }

  Future<List<Map<String, String>>> _getAvailableSigners() async {
    final availableSigners = <Map<String, String>>[];
    
    // Get all signer configurations from SignerConfigs
    final signerKeys = SignerConfigs.getAvailableSigners();
    
    // Check which signers are installed
    for (final signerKey in signerKeys) {
      try {
        final config = SignerConfigs.getConfig(signerKey);
        if (config != null) {
          final isInstalled = await CoreMethodChannel.isAppInstalled(config.packageName);
          if (isInstalled) {
            availableSigners.add({
              'key': signerKey,
              'displayName': config.displayName,
              'packageName': config.packageName,
              'icon': config.iconName,
            });
          }
        }
      } catch (e) {
        debugPrint('Error checking if $signerKey is installed: $e');
      }
    }
    
    return availableSigners;
  }

  Future<String?> _getLastUsedSigner() async {
    try {
      // Get current pubkey from LoginManager
      final currentPubkey = LoginManager.instance.currentState.account?.pubkey;
      if (currentPubkey == null) return null;
      
      // Get signer for this specific pubkey
      return await LoginManager.instance.getSignerForPubkey(currentPubkey);
    } catch (e) {
      debugPrint('Error getting last used signer: $e');
      return null;
    }
  }

  Widget _buildSignerOption(String signerKey, String displayName, String packageName, String iconName) {
    return ListTile(
      contentPadding: EdgeInsets.zero, // Remove default padding to align left
      leading: Container(
        width: 40.px,
        height: 40.px,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: ColorToken.surfaceContainer.of(context),
        ),
        child: ClipOval(
          child: CommonImage(
            iconName: iconName,
            width: 32.px,
            height: 32.px,
            package: 'ox_login',
          ),
        ),
      ),
      title: Text(displayName),
      subtitle: Text(packageName),
      onTap: () {
        Navigator.of(context).pop();
        _loginWithSelectedSigner(signerKey);
      },
    );
  }

  void _loginWithSelectedSigner(String signerKey) async {
    try {
      debugPrint('Starting login with signer: $signerKey');
      
      // Use LoginManager for signer login
      final result = await LoginManager.instance.loginWithSigner(signerKey);
      debugPrint('Signer login result: $result');
    } catch (e) {
      debugPrint('Signer login failed: $e');
      if (mounted) {
        CommonToast.instance.show(context, 'Login failed: ${e.toString()}');
      }
    }
  }

}
