import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ox_common/analytics/analytics.dart';
import 'package:posthog_flutter/posthog_flutter.dart';

class _Counter extends StatefulWidget {
  const _Counter();

  @override
  State<_Counter> createState() => _CounterState();
}

class _CounterState extends State<_Counter> {
  int taps = 0;

  @override
  Widget build(BuildContext context) => GestureDetector(
        onTap: () => setState(() => taps++),
        child: Text('taps $taps', textDirection: TextDirection.ltr),
      );
}

void main() {
  tearDown(() => Analytics.instance.replayReady$.value = false);

  testWidgets('the app keeps its state when the replay recorder goes in', (tester) async {
    await tester.pumpWidget(const AnalyticsReplayRoot(child: _Counter()));
    await tester.tap(find.byType(_Counter));
    await tester.pump();
    expect(find.text('taps 1'), findsOneWidget);
    expect(find.byType(PostHogWidget), findsNothing);

    Analytics.instance.replayReady$.value = true;
    await tester.pump();

    expect(find.byType(PostHogWidget), findsOneWidget);
    expect(find.text('taps 1'), findsOneWidget, reason: 'state moved, not rebuilt');
  });

  testWidgets('ReplayMask wraps its child in PostHog\'s mask', (tester) async {
    await tester.pumpWidget(const ReplayMask(child: Text('nsec1…', textDirection: TextDirection.ltr)));
    expect(find.byType(PostHogMaskWidget), findsOneWidget);
    expect(find.text('nsec1…'), findsOneWidget);
  });

  testWidgets('ReplayUnmask wraps its child in PostHog\'s unmask', (tester) async {
    await tester.pumpWidget(const ReplayUnmask(child: Text('How many people?', textDirection: TextDirection.ltr)));
    expect(find.byType(PostHogUnmaskWidget), findsOneWidget);
    expect(find.text('How many people?'), findsOneWidget);
  });
}
