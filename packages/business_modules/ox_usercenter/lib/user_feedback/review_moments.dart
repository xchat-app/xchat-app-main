import 'package:ox_call/ox_call.dart';

/// When to ask for a store rating: right after XChat just worked for
/// someone, not on a settings page most people never open.
///
/// - a call that stayed connected for at least [minCall] has just ended;
/// - leaving a chat after sending a message, once messages have gone out on
///   [daysWithMessages] different days.
///
/// Only decides "this is a good moment". How often the rating sheet may
/// actually appear is up to [AppReviewService] (days since install, app
/// launches, time since the last request) and the store's own quota.
class ReviewMoments {
  ReviewMoments({DateTime Function()? now}) : _now = now ?? DateTime.now;

  static const minCall = Duration(seconds: 60);
  static const daysWithMessages = 3;
  static const _keepDays = 7;

  final DateTime Function() _now;
  final Map<String, DateTime> _connectedAt = {};

  /// Feeds one call state change. True when a call that was connected for
  /// at least [minCall] has just ended (a reconnect doesn't reset the clock).
  bool onCallState(String sessionId, CallState state) {
    switch (state) {
      case CallState.connected:
        _connectedAt.putIfAbsent(sessionId, _now);
        return false;
      case CallState.ended:
      case CallState.failed:
        final connectedAt = _connectedAt.remove(sessionId);
        return connectedAt != null && _now().difference(connectedAt) >= minCall;
      default:
        return false;
    }
  }

  /// [days] (yyyy-mm-dd, oldest first) with today added, the last
  /// [_keepDays] kept.
  List<String> withToday(List<String> days) {
    final today = _day(_now());
    final out = days.where((d) => d != today).toList()..add(today);
    return out.length > _keepDays ? out.sublist(out.length - _keepDays) : out;
  }

  bool enoughMessageDays(List<String> days) => days.toSet().length >= daysWithMessages;

  static String _day(DateTime t) =>
      '${t.year.toString().padLeft(4, '0')}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';
}
