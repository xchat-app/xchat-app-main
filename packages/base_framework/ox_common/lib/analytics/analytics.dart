import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:ox_cache_manager/ox_cache_manager.dart';
import 'package:posthog_flutter/posthog_flutter.dart';

import '../store_shots/store_shots_flag.dart';

/// Usage stats and session replay, sent to PostHog.
///
/// Events record which steps people reach — onboarding, the paywall and what
/// happened at Play's purchase sheet, invites, the first message, calls — so
/// we can see where people give up. Each event carries only:
/// - PostHog's random id for this install (no `identify()`, no person
///   profile), the app version, OS, device model and language;
/// - the Play link the app was installed from (`utm_*` only);
/// - the kind of circle the account is in (`circle`: none, free,
///   paid_member, paid_owner; see [circleKindOf]), never which one;
/// - the small properties named at each call site (plan size, a reason code).
///
/// Session replay records every session (sample rate 1) as screenshots of the
/// app's own screens, with taps. Text and images are masked everywhere —
/// chats, contacts, the name and circle-name steps keep only their layout and
/// taps — except on the welcome, plan-size and paywall pages (all but the
/// circle's name), which hold nothing the user typed: they are wrapped in
/// [ReplayUnmask] and recorded as they are (that is where people give up). Password fields stay masked
/// even there (the SDK does that itself); private keys are wrapped in
/// [ReplayMask] and their pages are never unmasked. Paused during calls
/// ([setInCall]). Play's purchase sheet is another app and never recorded.
/// The widget tree must sit under [AnalyticsReplayRoot].
///
/// No feature flags, surveys or event autocapture.
///
/// Off when the build has no `POSTHOG_API_KEY` (forks, local builds), when
/// the user turns "Share anonymous usage data" off, while Tor is on (these
/// requests would bypass it), in Play screenshot mode, and on Firebase Test
/// Lab devices (Play's pre-launch robots). Replay follows the same switch.
class Analytics {
  Analytics._();

  static final Analytics instance = Analytics._();

  // Injected at build time by CI, like TURN_CREDENTIAL; not in the source.
  static const _apiKey = String.fromEnvironment('POSTHOG_API_KEY');
  static const _host = String.fromEnvironment('POSTHOG_HOST', defaultValue: 'https://eu.i.posthog.com');

  static const _enabledKey = 'analytics_enabled';
  // AppConfigHelper's key (ox_usercenter), read here so ox_common needn't
  // depend on it.
  static const _torKey = 'app_config_use_tor_network';
  static const _firstRunKey = 'analytics_first_run_day';
  static const _lastOpenKey = 'analytics_last_open_day';
  static const _lastMessageKey = 'analytics_last_message_day';
  static const _firstMessageKey = 'analytics_first_message_sent';
  static const _installSourceKey = 'analytics_install_source';

  static const _referrerChannel = MethodChannel('com.oxchat.nostr/install_referrer');

  /// Whether this build can send anything at all.
  bool get isAvailable => _apiKey.isNotEmpty && !kStoreShots && !_testLab;

  bool _testLab = false;

  /// The user's choice; on unless they turned it off.
  final ValueNotifier<bool> enabled$ = ValueNotifier<bool>(true);

  /// True once PostHog is set up with replay on; [AnalyticsReplayRoot] mounts
  /// the recorder then (it must be mounted after setup).
  final ValueNotifier<bool> replayReady$ = ValueNotifier<bool>(false);

  bool _torOn = false;
  bool _inCall = false;
  bool _ready = false;
  String? _circleKind;
  final List<_Pending> _pending = [];

  bool get _active => isAvailable && enabled$.value && !_torOn;

  /// Call once the account (if any) has been restored, so the first-run event
  /// can tell a new install from an update. Never throws.
  Future<void> start({required bool hasAccount}) async {
    if (!isAvailable || _ready) return;
    try {
      if (await _isTestLab()) {
        _testLab = true;
        _pending.clear();
        return;
      }
      final cache = OXCacheManager.defaultOXCacheManager;
      enabled$.value = await cache.getForeverData(_enabledKey, defaultValue: true) == true;
      _torOn = await cache.getForeverData(_torKey, defaultValue: false) == true;

      final config = PostHogConfig(_apiKey)
        ..host = _host
        ..captureApplicationLifecycleEvents = false
        ..preloadFeatureFlags = false
        ..sendFeatureFlagEvent = false
        ..surveys = false
        ..sessionReplay = true
        ..sessionReplayConfig = (PostHogSessionReplayConfig()
          // Masked unless a page is wrapped in ReplayUnmask: a page added
          // later never shows someone's chats by accident.
          ..maskAllTexts = true
          ..maskAllImages = true
          ..captureTouches = true
          ..sampleRate = 1.0)
        ..personProfiles = PostHogPersonProfiles.never
        ..optOut = !_active
        ..debug = kDebugMode;
      await Posthog().setup(config);
      replayReady$.value = true;
      // Not 'build': posthog-android reserves that key and drops it silently.
      await Posthog().register('xchat_build', kReleaseMode ? 'release' : 'debug');
      // Before first_run / app_opened, so those carry it too.
      if (_circleKind != null) await Posthog().register('circle', _circleKind!);
      _ready = true;
      // A call that started while this was setting up.
      if (_inCall) await _applyReplay();

      await _registerInstallSource();
      await _firstRunAndDailyOpen(cache, hasAccount: hasAccount);

      final pending = List.of(_pending);
      _pending.clear();
      for (final p in pending) {
        capture(p.event, p.properties);
      }
    } catch (e) {
      debugPrint('[Analytics] setup failed: $e');
    }
  }

  /// The account's kind of circle ([circleKindOf]); every event from here on
  /// carries it as `circle`, so returning users can be told apart by what
  /// they use. Can be called before [start].
  Future<void> setCircleKind(String kind) async {
    if (kind == _circleKind) return;
    _circleKind = kind;
    if (!_ready) return; // start() registers it
    try {
      await Posthog().register('circle', kind);
    } catch (_) {}
  }

  /// Records [event]. Properties must not identify a person or a circle.
  void capture(String event, [Map<String, Object>? properties]) {
    if (!isAvailable) return;
    if (!_ready) {
      if (_pending.length < 50) _pending.add(_Pending(event, properties));
      return;
    }
    if (!_active) return;
    unawaited(Posthog().capture(eventName: event, properties: properties).catchError((_) {}));
  }

  /// A message went out. Sends `first_message_sent` once per install and
  /// `message_sent` at most once a day, not one event per message.
  Future<void> messageSent({required String kind, required bool group}) async {
    if (!_active) return;
    try {
      final cache = OXCacheManager.defaultOXCacheManager;
      final props = <String, Object>{'kind': kind, 'chat': group ? 'group' : 'direct'};
      if (await cache.getForeverData(_firstMessageKey, defaultValue: false) != true) {
        await cache.saveForeverData(_firstMessageKey, true);
        capture('first_message_sent', props);
      }
      final today = _today();
      if (await cache.getForeverData(_lastMessageKey, defaultValue: '') != today) {
        await cache.saveForeverData(_lastMessageKey, today);
        capture('message_sent', props);
      }
    } catch (_) {}
  }

  /// "Share anonymous usage data" in Advanced settings.
  Future<void> setEnabled(bool value) async {
    enabled$.value = value;
    await OXCacheManager.defaultOXCacheManager.saveForeverData(_enabledKey, value);
    await _apply();
  }

  /// Tor was switched on or off.
  Future<void> setTorOn(bool value) async {
    _torOn = value;
    await _apply();
  }

  /// A call started or every call ended. Replay pauses for the call: the
  /// video is a texture the recorder blacks out anyway, and a screenshot a
  /// second must not cost a call frames.
  Future<void> setInCall(bool value) async {
    if (value == _inCall) return;
    _inCall = value;
    await _applyReplay();
  }

  Future<void> _apply() async {
    if (!_ready) return;
    try {
      if (_active) {
        await Posthog().optIn();
      } else {
        await Posthog().optOut();
      }
    } catch (_) {}
    await _applyReplay();
  }

  /// Opting in restarts replay only if opting out stopped it; an app started
  /// with stats off, or a call, needs it started here. Opting out stops it.
  Future<void> _applyReplay() async {
    if (!_ready || !_active) return;
    try {
      final recording = await Posthog().isSessionReplayActive();
      if (_inCall && recording) {
        await Posthog().stopSessionRecording();
      } else if (!_inCall && !recording) {
        await Posthog().startSessionRecording();
      }
    } catch (_) {}
  }

  /// `first_run` once per install, `app_opened` once per day. An update from
  /// a build without analytics also gets a `first_run`, with `had_account`.
  Future<void> _firstRunAndDailyOpen(OXCacheManager cache, {required bool hasAccount}) async {
    final today = _today();
    final firstDay = await cache.getForeverData(_firstRunKey, defaultValue: '') as String;
    if (firstDay.isEmpty) {
      await cache.saveForeverData(_firstRunKey, today);
      capture('first_run', {'had_account': hasAccount});
    }
    if (await cache.getForeverData(_lastOpenKey, defaultValue: '') != today) {
      await cache.saveForeverData(_lastOpenKey, today);
      final since = firstDay.isEmpty ? 0 : DateTime.now().difference(DateTime.parse(firstDay)).inDays;
      capture('app_opened', {'logged_in': hasAccount, 'days_since_first_run': since});
    }
  }

  /// The `referrer` of the Play link the app came from, e.g.
  /// `utm_source=xchat.chat&utm_medium=geo&utm_campaign=<page>` from the
  /// website, or `utm_source=google-play&utm_medium=organic` from Play search.
  /// Only `utm_*` values are kept. Read once, then remembered.
  Future<void> _registerInstallSource() async {
    if (!Platform.isAndroid) return;
    final cache = OXCacheManager.defaultOXCacheManager;
    var stored = await cache.getForeverData(_installSourceKey, defaultValue: '') as String;
    if (stored.isEmpty) {
      String? referrer;
      try {
        final result = await _referrerChannel
            .invokeMethod<Map<Object?, Object?>>('get')
            .timeout(const Duration(seconds: 5));
        referrer = result?['referrer'] as String?;
      } catch (_) {}
      if (referrer == null) return; // try again next launch
      stored = referrer.isEmpty ? '-' : referrer;
      await cache.saveForeverData(_installSourceKey, stored);
    }
    if (stored == '-') return;
    Map<String, String> params;
    try {
      params = Uri.splitQueryString(stored);
    } catch (_) {
      return;
    }
    for (final key in const ['utm_source', 'utm_medium', 'utm_campaign']) {
      final value = params[key];
      if (value == null || value.isEmpty) continue;
      await Posthog().register('install_$key', value.length > 100 ? value.substring(0, 100) : value);
    }
  }

  static Future<bool> _isTestLab() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _referrerChannel.invokeMethod<bool>('isTestLab') ?? false;
    } catch (_) {
      return false;
    }
  }

  static String _today() {
    final now = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${now.year}-${two(now.month)}-${two(now.day)}';
  }
}

/// Puts PostHog's replay recorder around the app once [Analytics] has set
/// PostHog up (mounted earlier, it never starts). Wrap the root widget.
/// The app keeps its state when the recorder goes in: [child] is moved, not
/// rebuilt.
class AnalyticsReplayRoot extends StatefulWidget {
  const AnalyticsReplayRoot({super.key, required this.child});

  final Widget child;

  @override
  State<AnalyticsReplayRoot> createState() => _AnalyticsReplayRootState();
}

class _AnalyticsReplayRootState extends State<AnalyticsReplayRoot> {
  final GlobalKey _childKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: Analytics.instance.replayReady$,
      builder: (context, ready, _) {
        final child = KeyedSubtree(key: _childKey, child: widget.child);
        return ready ? PostHogWidget(child: child) : child;
      },
    );
  }
}

/// Shows [child] in session replay as it is; everything else has its text and
/// images masked. Only for pages with nothing the user typed or received
/// (welcome, plan size, paywall). Never wrap a page with messages, names,
/// contacts, keys or invite links: this also overrides a [ReplayMask] inside
/// it (password fields stay masked).
class ReplayUnmask extends StatelessWidget {
  const ReplayUnmask({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => PostHogUnmaskWidget(child: child);
}

/// Blacks [child] out in session replay. For private keys and anything else
/// replay must never show; password fields are masked without it.
class ReplayMask extends StatelessWidget {
  const ReplayMask({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => PostHogMaskWidget(child: child);
}

class _Pending {
  _Pending(this.event, this.properties);
  final String event;
  final Map<String, Object>? properties;
}
