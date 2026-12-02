import 'package:flutter_test/flutter_test.dart';
import 'package:ox_call/ox_call.dart';
import 'package:ox_usercenter/user_feedback/review_moments.dart';

void main() {
  late DateTime now;
  late ReviewMoments moments;

  setUp(() {
    now = DateTime(2026, 12, 3, 20, 0, 0);
    moments = ReviewMoments(now: () => now);
  });

  group('calls', () {
    test('a call connected for a minute or more is a good moment', () {
      expect(moments.onCallState('a', CallState.initiating), isFalse);
      expect(moments.onCallState('a', CallState.connected), isFalse);
      now = now.add(const Duration(seconds: 75));
      expect(moments.onCallState('a', CallState.ended), isTrue);
    });

    test('a short call is not', () {
      moments.onCallState('a', CallState.connected);
      now = now.add(const Duration(seconds: 20));
      expect(moments.onCallState('a', CallState.ended), isFalse);
    });

    test('a call that never connected is not', () {
      moments.onCallState('a', CallState.ringing);
      now = now.add(const Duration(minutes: 5));
      expect(moments.onCallState('a', CallState.ended), isFalse);
    });

    test('a reconnect keeps the first connect time', () {
      moments.onCallState('a', CallState.connected);
      now = now.add(const Duration(seconds: 50));
      moments.onCallState('a', CallState.reconnecting);
      moments.onCallState('a', CallState.connected);
      now = now.add(const Duration(seconds: 15));
      expect(moments.onCallState('a', CallState.ended), isTrue);
    });

    test('each call ends once', () {
      moments.onCallState('a', CallState.connected);
      now = now.add(const Duration(minutes: 2));
      expect(moments.onCallState('a', CallState.ended), isTrue);
      expect(moments.onCallState('a', CallState.ended), isFalse);
    });
  });

  group('message days', () {
    test('counts different days, not messages', () {
      var days = moments.withToday([]);
      days = moments.withToday(days);
      expect(days, ['2026-12-03']);
      expect(moments.enoughMessageDays(days), isFalse);

      now = now.add(const Duration(days: 1));
      days = moments.withToday(days);
      expect(moments.enoughMessageDays(days), isFalse);

      now = now.add(const Duration(days: 5));
      days = moments.withToday(days);
      expect(days, ['2026-12-03', '2026-12-04', '2026-12-09']);
      expect(moments.enoughMessageDays(days), isTrue);
    });

    test('keeps only the last week of days', () {
      var days = <String>[];
      for (var i = 0; i < 10; i++) {
        days = moments.withToday(days);
        now = now.add(const Duration(days: 1));
      }
      expect(days.length, 7);
      expect(days.last, '2026-12-12');
    });
  });
}
