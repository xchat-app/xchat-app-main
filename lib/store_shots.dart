// Store screenshot mode: walks the real screens for tool/store_shots/capture.sh.
//
// Only reachable from AppInitializer behind kStoreShots; a normal build drops
// it. The data comes from ox_common's store_shots_seed.dart.

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:ox_call/ox_call.dart';
import 'package:ox_chat/page/session/chat_message_page.dart';
import 'package:ox_common/component.dart';
import 'package:ox_common/login/login_manager.dart';
import 'package:ox_common/navigator/navigator.dart';
import 'package:ox_common/store_shots/store_shots_seed.dart';
import 'package:ox_localizable/ox_localizable.dart';
import 'package:ox_usercenter/page/settings/qr_code_display_page.dart';
import 'package:ox_usercenter/utils/invite_link_manager.dart';

class StoreShots {
  StoreShots._();

  /// In place of auto login: waits for capture.sh to push the content, plants
  /// it, then shows each screen in turn once the app is up.
  static Future<void> start() async {
    try {
      final content = await StoreShotsFiles.readContent();
      final seed = await StoreShotsSeed.plant(content);
      _walk(content, seed);
    } catch (e, stack) {
      debugPrint('[StoreShots] could not start: $e\n$stack');
    }
  }

  static Future<void> _walk(StoreShotsContent content, StoreShotsSeed seed) async {
    try {
      await WidgetsBinding.instance.waitUntilFirstFrameRasterized;
      // The launch page fades into the home page over a second.
      await _settle(4000);

      // 1. The two-person chat, pictures and all.
      final private = seed.privateSession;
      if (private != null) {
        ChatMessagePage.open(context: null, communityItem: private);
        await _settle(3500);
        await StoreShotsFiles.ready('private');
        _pop();
      }

      // 2. The group.
      ChatMessagePage.open(context: null, communityItem: seed.groupSession);
      await _settle(3500);
      await StoreShotsFiles.ready('group');

      // 3. Deleting a message, for everyone: the choices Delete shows on a
      //    long-press (chat_general_handler.dart _buildDeleteOptions), over
      //    the same group.
      final chatContext = OXNavigator.rootContext;
      if (!chatContext.mounted) return;
      CLPicker.show<int>(
        context: chatContext,
        title: Localized.text('ox_chat.message_delete_hint'),
        items: [
          CLPickerItem(label: Localized.text('ox_chat.delete_message_me_action_mode'), value: 0),
          CLPickerItem(
            label: Localized.text('ox_chat.delete_message_everyone_action_mode'),
            value: 1,
            isDestructive: true,
          ),
        ],
      );
      await _settle(1500);
      await StoreShotsFiles.ready('delete');
      _pop(); // the picker
      _pop(); // the group

      // 4. The call: connected video when the content has pictures for the
      //    cameras, otherwise an incoming voice call ringing. The session is
      //    not CallManager's, so nothing is signalled to anyone.
      final video = content.callVideo != null;
      final myPubkey = LoginManager.instance.currentPubkey;
      final otherPubkey = seed.pubkeys[content.call]!;
      OXNavigator.pushPage(
        null,
        (_) => CallPage(
          session: CallSession(
            sessionId: 'store-shots',
            privateGroupId: '',
            localPubkey: myPubkey,
            remotePubkey: otherPubkey,
            participantPubkeys: [myPubkey, otherPubkey],
            callType: video ? CallType.video : CallType.audio,
            direction: CallDirection.incoming,
            state: video ? CallState.connected : CallState.ringing,
            startTime: DateTime.now().millisecondsSinceEpoch,
          ),
        ),
        type: OXPushPageType.present,
        fullscreenDialog: true,
      );
      await _settle(2500);
      // The call page has no app bar to set the status bar, so it keeps the
      // light theme's dark icons, unreadable on its dark background.
      SystemChrome.setSystemUIOverlayStyle(SystemUiOverlayStyle.light);
      await _settle(300);
      await StoreShotsFiles.ready('call');
      _pop();

      // 5. The circle's invite: link and QR code, from the seeded invite code
      //    (no server call).
      final circle = LoginManager.instance.currentCircle!;
      OXNavigator.pushPage(null, (_) => QRCodeDisplayPage(inviteType: InviteType.circle, circle: circle));
      await _settle(3000);
      await StoreShotsFiles.ready('invite');

      await StoreShotsFiles.done();
    } catch (e, stack) {
      debugPrint('[StoreShots] walk failed: $e\n$stack');
    }
  }

  static Future<void> _settle(int milliseconds) async {
    await Future.delayed(Duration(milliseconds: milliseconds));
    await WidgetsBinding.instance.endOfFrame;
  }

  static void _pop() {
    OXNavigator.navigatorKey.currentState?.pop();
  }
}
