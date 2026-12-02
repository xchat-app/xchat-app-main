import 'dart:async';

import 'package:ox_cache_manager/ox_cache_manager.dart';
import 'package:ox_call/ox_call.dart';
import 'package:ox_common/analytics/analytics.dart';
import 'package:ox_common/log_util.dart';
import 'package:ox_common/store_shots/store_shots_flag.dart';

import 'app_review_service.dart';
import 'review_moments.dart';
import 'review_prompt_controller.dart';

/// Asks for a store rating with the platform's own in-app sheet.
///
/// The good moments are in [ReviewMoments] (after a real call, after
/// chatting on a few different days); the profile and About page hooks are
/// older ones, kept. [AppReviewService] limits how often any of them may
/// ask: not before 3 days and 5 launches, then 60 days and 5 launches between
/// requests, and the store adds its own quota on top.
class AppReviewManager {
  AppReviewManager._internal() : controller = AppReviewPromptController(
    service: AppReviewService(
      config: const AppReviewConfig(
        appStoreId: '6747972868',
        googlePlayId: 'com.oxchat.lite',
        // These requests come unasked: if the in-app sheet can't show, do
        // nothing rather than throw people out to the store page.
        openStoreListingFallback: false,
        minimumInstallDuration: Duration(days: 3),
        minimumAppLaunches: 5,
        minimumIntervalBetweenPrompts: Duration(days: 60),
        remindLaunches: 5,
      ),
    ),
  );

  static final AppReviewManager instance = AppReviewManager._internal();

  static const _messageDaysKey = 'review_message_days';

  final AppReviewPromptController controller;
  final ReviewMoments _moments = ReviewMoments();
  bool _prepared = false;
  bool _listeningToCalls = false;
  bool _sentInThisChat = false;

  Future<void> prepare() async {
    _listenToCalls();
    if (_prepared) {
      return;
    }
    try {
      await controller.prepare();
      _prepared = true;
    } catch (error, stack) {
      LogUtil.e('AppReviewManager.prepare failed: $error\n$stack');
    }
  }

  Future<void> onProfileUpdated() async {
    await _maybeTriggerReview('profile');
  }

  Future<void> onEnterAboutPage() async {
    await _maybeTriggerReview('about');
  }

  /// A message went out. Remembers the day; the ask itself waits until the
  /// user leaves the chat ([onLeftChat]) so it never lands mid-conversation.
  Future<void> onMessageSent() async {
    _sentInThisChat = true;
    try {
      final cache = OXCacheManager.defaultOXCacheManager;
      final days = _moments.withToday(await _messageDays(cache));
      await cache.saveForeverData(_messageDaysKey, days);
    } catch (error) {
      LogUtil.e('AppReviewManager.onMessageSent failed: $error');
    }
  }

  /// The chat page closed.
  Future<void> onLeftChat() async {
    if (!_sentInThisChat) {
      return;
    }
    _sentInThisChat = false;
    try {
      final days = await _messageDays(OXCacheManager.defaultOXCacheManager);
      if (!_moments.enoughMessageDays(days)) {
        return;
      }
    } catch (_) {
      return;
    }
    // Let the chat page finish closing first.
    await Future.delayed(const Duration(milliseconds: 600));
    await _maybeTriggerReview('chat');
  }

  void _listenToCalls() {
    if (_listeningToCalls || kStoreShots) {
      return;
    }
    _listeningToCalls = true;
    CallManager().addStateListener((session) {
      if (_moments.onCallState(session.sessionId, session.state)) {
        // Let the call screen close first.
        Future.delayed(const Duration(seconds: 2), () => _maybeTriggerReview('call'));
      }
    });
  }

  Future<List<String>> _messageDays(OXCacheManager cache) async {
    final saved = await cache.getForeverData(_messageDaysKey, defaultValue: const <String>[]);
    return saved is List ? saved.whereType<String>().toList() : <String>[];
  }

  Future<void> _maybeTriggerReview(String trigger) async {
    if (kStoreShots) {
      return;
    }
    await prepare();
    try {
      final outcome = await controller.triggerReview();
      LogUtil.d('App review outcome ($trigger): $outcome');
      if (outcome == AppReviewOutcome.prompted) {
        // The store decides whether the sheet really shows; this counts asks.
        Analytics.instance.capture('review_requested', {'trigger': trigger});
      }
    } catch (error, stack) {
      LogUtil.e('Failed to trigger app review: $error\n$stack');
    }
  }
}
