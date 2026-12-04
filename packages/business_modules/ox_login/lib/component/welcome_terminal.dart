import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:ox_common/utils/adapt.dart';
import 'package:ox_localizable/ox_localizable.dart';

const Color _accent = Color(0xFF4AF29B);
const Color _grey = Color(0xFF9AA39F);

double _ease(double v) => 1 - pow(1 - v, 3).toDouble();

/// 0 → 1 over [d] seconds from [a], eased.
double _prog(double t, double a, double d) => _ease(((t - a) / d).clamp(0.0, 1.0));

String _tr(String key) => Localized.text('ox_login.$key');

/// The top of the welcome page: the store video's scenes as a carousel.
///
/// Over near-black, rows of hex drift upwards. Each page is one scene of the
/// video (what the server stores, no phone number, delete for everyone, Tor,
/// invite only, calls, deleting a circle) drawn live, with its headline
/// typing itself out under a green block cursor; the page glitches for a
/// moment as it changes. Pages turn every few seconds unless the system asks
/// for no animation (then each page stands finished); swiping and the dots
/// work either way.
class WelcomeTerminal extends StatefulWidget {
  const WelcomeTerminal({super.key, required this.background});

  final Color background;

  @override
  State<WelcomeTerminal> createState() => _WelcomeTerminalState();
}

class _WelcomeTerminalState extends State<WelcomeTerminal> with SingleTickerProviderStateMixin {
  /// Seconds each scene stays, in the video's order.
  static const _seconds = [5.0, 4.4, 4.4, 4.4, 3.8, 3.8, 4.6];

  /// Seconds of glitch when the page changes.
  static const double _glitchSeconds = 0.28;

  late final Ticker _ticker;

  /// Seconds since the page opened.
  final ValueNotifier<double> _time = ValueNotifier(0);

  int _index = 0;
  double _sceneStart = 0;
  bool _changed = false;
  bool _still = false;

  /// Width of the column the scenes are laid out in.
  double _width = 300;

  final Map<String, double> _headlineSizes = {};

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onTick)..start();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = MediaQuery.disableAnimationsOf(context);
  }

  @override
  void dispose() {
    _ticker.dispose();
    _time.dispose();
    super.dispose();
  }

  void _onTick(Duration elapsed) {
    if (_still) return;
    final t = elapsed.inMicroseconds / 1e6;
    _time.value = t;
    if (t - _sceneStart >= _seconds[_index]) _show((_index + 1) % _seconds.length);
  }

  void _show(int index) {
    setState(() {
      _index = index;
      _sceneStart = _time.value;
      _changed = true;
    });
  }

  void _onSwipe(DragEndDetails d) {
    final v = d.primaryVelocity ?? 0;
    if (v.abs() < 200) return;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final forward = rtl ? v > 0 : v < 0;
    _show((_index + (forward ? 1 : _seconds.length - 1)) % _seconds.length);
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onHorizontalDragEnd: _onSwipe,
      child: Stack(
        fit: StackFit.expand,
        children: [
          RepaintBoundary(
            child: CustomPaint(painter: _HexPainter(_time, background: widget.background)),
          ),
          SafeArea(
            bottom: false,
            child: Padding(
              padding: EdgeInsets.fromLTRB(24.px, 20.px, 24.px, 4.px),
              child: LayoutBuilder(builder: (context, box) {
                _width = box.maxWidth;
                return ValueListenableBuilder<double>(
                  valueListenable: _time,
                  builder: (context, clock, _) {
                    final t = _still ? 100.0 : clock - _sceneStart;
                    final glitch = _changed && t < _glitchSeconds ? 1 - t / _glitchSeconds : 0.0;
                    final seed = (clock * 30).floor();
                    // As in the video: the headline, and the scene right
                    // under it. Both hang from a fixed point, so the headline
                    // doesn't move between pages; on a short screen they
                    // shrink together.
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Padding(
                            padding: EdgeInsets.only(top: box.maxHeight * 0.11),
                            child: Align(
                              alignment: Alignment.topCenter,
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.topCenter,
                                child: SizedBox(
                                  width: box.maxWidth,
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      _Glitch(amount: glitch, seed: seed, child: _headline(_index, t)),
                                      SizedBox(height: 22.px),
                                      _Glitch(
                                        amount: glitch,
                                        seed: seed + 7,
                                        child: _scene(_index, t, clock),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        SizedBox(height: 8.px),
                        _buildDots(),
                      ],
                    );
                  },
                );
              }),
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------- headline

  /// The largest size (33 at most) at which both lines and the cursor fit
  /// on one line each, as in the video.
  double _headlineSize(List<String> lines) {
    final key = '${lines.join('\n')}@$_width';
    return _headlineSizes[key] ??= () {
      final dir = Directionality.of(context);
      double widest(double s) => lines
          .map((l) => (TextPainter(
                text: TextSpan(text: l, style: TextStyle(fontSize: s, fontWeight: FontWeight.w700)),
                textDirection: dir,
                maxLines: 1,
              )..layout())
                  .width)
          .reduce(max);
      var size = 33.px;
      while (size > 20.px && widest(size) + size * 0.42 + 8.px > _width) {
        size -= 1;
      }
      return size;
    }();
  }

  /// Line 1 types in, then line 2; the cursor follows the typing and then
  /// blinks at the end of line 2. The box keeps the height of two 33-point
  /// lines, so the scene under it starts at the same place on every page.
  Widget _headline(int index, double t) {
    final lines = [_tr('welcome_h${index + 1}_1'), _tr('welcome_h${index + 1}_2')];
    final fontSize = _headlineSize(lines);
    final style = TextStyle(
      fontSize: fontSize,
      height: 1.21,
      fontWeight: FontWeight.w700,
      color: Colors.white,
    );
    final cursorLine = t < 0.5 ? 0 : 1;
    final spans = <InlineSpan>[];
    for (var i = 0; i < 2; i++) {
      final chars = lines[i].characters;
      final start = 0.05 + i * 0.45;
      final dur = min(0.55, chars.length * 0.028);
      final n = (chars.length * ((t - start) / dur).clamp(0.0, 1.0)).floor();
      spans.add(TextSpan(
        text: chars.take(n).toString(),
        style: i == 1 ? const TextStyle(color: _accent) : null,
      ));
      if (i == cursorLine) {
        final on = n < chars.length || t < 1.4 || (t * 3).floor().isEven;
        spans.add(WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: Padding(
            padding: EdgeInsetsDirectional.only(start: 6.px),
            child: Container(
              width: fontSize * 0.42,
              height: fontSize * 0.86,
              color: on ? _accent : Colors.transparent,
            ),
          ),
        ));
      }
      // The untyped rest keeps its place, transparent.
      spans.add(TextSpan(
        text: chars.skip(n).toString(),
        style: const TextStyle(color: Colors.transparent),
      ));
      if (i == 0) spans.add(const TextSpan(text: '\n'));
    }
    return SizedBox(
      height: 33.px * 1.21 * 2 + 2,
      width: double.infinity,
      child: Align(
        alignment: AlignmentDirectional.topStart,
        child: Text.rich(TextSpan(style: style, children: spans), maxLines: 2),
      ),
    );
  }

  Widget _buildDots() {
    return Row(
      children: [
        for (int i = 0; i < _seconds.length; i++)
          Semantics(
            button: true,
            label: '${i + 1} / ${_seconds.length}',
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => _show(i),
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: 3.px, vertical: 10.px),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 300),
                  width: i == _index ? 22.px : 6.px,
                  height: 6.px,
                  decoration: BoxDecoration(
                    color: i == _index ? _accent : Colors.white.withValues(alpha: 0.3),
                    borderRadius: BorderRadius.circular(3.px),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  // ------------------------------------------------------------------ scenes

  Widget _scene(int index, double t, double clock) {
    switch (index) {
      case 0:
        return _serverScene(t, clock);
      case 1:
        return _keyScene(t);
      case 2:
        return _deleteScene(t, clock);
      case 3:
        return _torScene(t);
      case 4:
        return _inviteScene(t);
      case 5:
        return _callScene(t);
      default:
        return _circleScene(t, clock);
    }
  }

  TextStyle _mono(double size, Color color) =>
      TextStyle(fontFamily: 'monospace', fontSize: size, color: color, height: 1.35);

  Widget _fade(double a, Widget child, {double rise = 8}) => Opacity(
        opacity: a,
        child: Transform.translate(offset: Offset(0, (1 - a) * rise), child: child),
      );

  /// A code comment in the video's monospace (scripts it lacks fall back to
  /// the system font).
  Widget _note(String text, double a, {Color color = _grey}) =>
      _fade(a, Text('// $text', style: _mono(13.5.px, color)));

  BoxDecoration get _card => BoxDecoration(
        color: const Color(0xFF0A0F0E).withValues(alpha: 0.94),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: _accent.withValues(alpha: 0.35), width: 1.2),
      );

  /// 1. Even the server can't read it: the event as the server holds it.
  Widget _serverScene(double t, double clock) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        _note(_tr('welcome_server_stores'), _prog(t, 0.3, 0.4), color: _accent),
        SizedBox(height: 10.px),
        Opacity(opacity: _prog(t, 0.3, 0.5), child: Center(child: _CipherCard(clock: clock))),
        SizedBox(height: 14.px),
        _fade(
          _prog(t, 2.0, 0.4),
          Row(
            children: [
              Icon(Icons.lock_rounded, size: 16.px, color: _accent),
              SizedBox(width: 8.px),
              Expanded(
                child: Text(
                  _tr('welcome_decrypted'),
                  style: _mono(13.5.px, Colors.white.withValues(alpha: 0.62)),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// 2. No phone number, no email: what an account doesn't need, struck out.
  Widget _keyScene(double t) {
    final rows = [
      for (var i = 1; i <= 4; i++) [_tr('welcome_row${i}_k'), _tr('welcome_row${i}_v')],
    ];
    return Opacity(
      opacity: _prog(t, 0.3, 0.4),
      child: _table(rows, t, struck: 3, appear: const [0.6, 0.9, 1.2, 1.6]),
    );
  }

  /// 3. Delete for everyone: your message breaks up and is gone.
  Widget _deleteScene(double t, double clock) {
    final glitch = t > 1.3 && t < 1.6 ? 1 - (t - 1.3) / 0.3 : 0.0;
    final gone = _prog(t, 1.55, 0.3);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: double.infinity,
          padding: EdgeInsets.all(14.px),
          decoration: _card,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _bubble(_tr('welcome_chat_1'), mine: false, a: _prog(t, 0.2, 0.3), tint: const Color(0xFF3F5A52)),
              SizedBox(height: 8.px),
              _bubble(_tr('welcome_chat_2'), mine: false, a: _prog(t, 0.45, 0.3), tint: const Color(0xFF5A4A66)),
              SizedBox(height: 8.px),
              Opacity(
                opacity: 1 - gone,
                child: _Glitch(
                  amount: glitch,
                  seed: (clock * 30).floor(),
                  child: _bubble(_tr('welcome_chat_3'), mine: true, a: _prog(t, 0.7, 0.3)),
                ),
              ),
            ],
          ),
        ),
        SizedBox(height: 14.px),
        _note(_tr('welcome_delete_note'), _prog(t, 1.8, 0.4)),
      ],
    );
  }

  Widget _bubble(String text, {required bool mine, required double a, Color? tint}) {
    final bubble = Container(
      constraints: BoxConstraints(maxWidth: _width * 0.66),
      padding: EdgeInsets.symmetric(horizontal: 12.px, vertical: 8.px),
      decoration: BoxDecoration(
        gradient: mine
            ? const LinearGradient(colors: [Color(0xFF818CF8), Color(0xFFC084FC)])
            : null,
        color: mine ? null : const Color(0xFF1E2422),
        borderRadius: BorderRadius.circular(14.px),
      ),
      child: Text(text, style: TextStyle(fontSize: 13.5.px, color: Colors.white, height: 1.3)),
    );
    return _fade(
      a,
      Row(
        mainAxisAlignment: mine ? MainAxisAlignment.end : MainAxisAlignment.start,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (!mine) ...[
            Container(
              width: 24.px,
              height: 24.px,
              decoration: BoxDecoration(color: tint, shape: BoxShape.circle),
              child: Icon(Icons.person_rounded, size: 15.px, color: Colors.white70),
            ),
            SizedBox(width: 8.px),
          ],
          Flexible(child: bubble),
        ],
      ),
      rise: 6,
    );
  }

  /// 4. One switch, messages through Tor: you → tor → tor → tor → server.
  Widget _torScene(double t) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Opacity(
          opacity: _prog(t, 0.3, 0.4),
          child: SizedBox(
            width: double.infinity,
            height: 92.px,
            child: CustomPaint(
              painter: _TorPainter(
                t: t,
                you: _tr('welcome_you'),
                server: _tr('welcome_server'),
                rtl: Directionality.of(context) == TextDirection.rtl,
                scale: 1.px,
              ),
            ),
          ),
        ),
        SizedBox(height: 12.px),
        _note(_tr('welcome_tor_note'), _prog(t, 1.6, 0.4)),
      ],
    );
  }

  /// 5. Only people you invite: an invite code being scanned.
  Widget _inviteScene(double t) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Center(
          child: Opacity(
            opacity: _prog(t, 0.2, 0.4),
            child: Container(
              padding: EdgeInsets.all(14.px),
              decoration: _card,
              child: SizedBox(
                width: 150.px,
                height: 150.px,
                child: CustomPaint(painter: _QrPainter(scan: t > 0.4 ? ((t - 0.4) * 0.7) % 1 : -1)),
              ),
            ),
          ),
        ),
        SizedBox(height: 16.px),
        _note(_tr('welcome_invite_note'), _prog(t, 0.8, 0.4)),
      ],
    );
  }

  /// 6. Voice and video calls, encrypted end to end: an incoming call.
  Widget _callScene(double t) {
    final size = 70.px;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Center(
          child: Opacity(
            opacity: _prog(t, 0.2, 0.4),
            child: SizedBox(
              width: 220.px,
              height: 178.px,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned.fill(
                    child: CustomPaint(
                      painter: _RingsPainter(t: t, center: Offset(110.px, 20.px + size / 2), inner: size / 2 + 4.px),
                    ),
                  ),
                  Positioned(
                    top: 20.px,
                    left: 110.px - size / 2,
                    child: Container(
                      width: size,
                      height: size,
                      decoration: const BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [Color(0xFF818CF8), Color(0xFFC084FC)],
                        ),
                      ),
                      child: Icon(Icons.person_rounded, color: Colors.white, size: 40.px),
                    ),
                  ),
                  Positioned(
                    top: 20.px + size - 22.px,
                    left: 110.px + size / 2 - 20.px,
                    child: Container(
                      width: 24.px,
                      height: 24.px,
                      decoration: BoxDecoration(
                        color: const Color(0xFF0A0F0E),
                        shape: BoxShape.circle,
                        border: Border.all(color: _accent, width: 1.5),
                      ),
                      child: Icon(Icons.lock_rounded, size: 13.px, color: _accent),
                    ),
                  ),
                  Positioned(
                    top: 20.px + size + 12.px,
                    left: 0,
                    right: 0,
                    child: Column(
                      children: [
                        Text(
                          _tr('welcome_call_name'),
                          style: TextStyle(fontSize: 15.px, fontWeight: FontWeight.w600, color: Colors.white),
                        ),
                        SizedBox(height: 14.px),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            _callButton(const Color(0xFFEF4444), Icons.call_end_rounded),
                            SizedBox(width: 48.px),
                            _callButton(const Color(0xFF22C55E), Icons.call_rounded),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        SizedBox(height: 14.px),
        _note(_tr('welcome_call_note'), _prog(t, 0.8, 0.4)),
      ],
    );
  }

  Widget _callButton(Color color, IconData icon) => Container(
        width: 36.px,
        height: 36.px,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        child: Icon(icon, color: Colors.white, size: 19.px),
      );

  /// 7. Done with a circle? Delete it for good: what is wiped.
  Widget _circleScene(double t, double clock) {
    final rows = [
      for (var i = 1; i <= 3; i++) [_tr('welcome_wiped${i}_k'), _tr('welcome_wiped${i}_v')],
    ];
    final glitch = t > 0.7 && t < 0.95 ? 1 - (t - 0.7) / 0.25 : 0.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        _note(_tr('welcome_circle_note'), _prog(t, 0.3, 0.4)),
        SizedBox(height: 14.px),
        Opacity(
          opacity: _prog(t, 0.7, 0.25),
          child: _Glitch(
            amount: glitch,
            seed: (clock * 30).floor(),
            child: _table(rows, t, struck: 0, appear: const [0.95, 1.25, 1.55]),
          ),
        ),
      ],
    );
  }

  bool get _denseScript =>
      const {'zh', 'ja', 'ko', 'th', 'hi'}.contains(Localizations.localeOf(context).languageCode);

  /// Rows of [name, value]: names may be struck through, values type in.
  Widget _table(List<List<String>> rows, double t, {required int struck, required List<double> appear}) {
    final style = _mono(15.px, Colors.white);
    final dir = Directionality.of(context);
    final inner = _width - 38.px;
    final keyWidth = min(
      inner * 0.48,
      rows
              .map((r) => (TextPainter(text: TextSpan(text: r[0], style: style), textDirection: dir)..layout()).width)
              .reduce(max) +
          20.px,
    );
    return Container(
      width: double.infinity,
      padding: EdgeInsets.symmetric(horizontal: 18.px, vertical: 12.px),
      decoration: _card,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < rows.length; i++)
            Padding(
              padding: EdgeInsets.symmetric(vertical: 5.px),
              child: Opacity(
                opacity: _prog(t, appear[i], 0.25),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: keyWidth,
                      child: Align(
                        alignment: AlignmentDirectional.topStart,
                        heightFactor: 1,
                        child: _struck(rows[i][0], i < struck ? _prog(t, appear[i] + 0.15, 0.3) : null, style),
                      ),
                    ),
                    Expanded(child: _typed(rows[i][1], _prog(t, appear[i] + 0.2, 0.35), style)),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _struck(String text, double? p, TextStyle style) {
    final label = Text(text, style: style.copyWith(color: p == null ? Colors.white : _grey));
    if (p == null || p <= 0) return label;
    return Stack(
      children: [
        label,
        Positioned.fill(
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: FractionallySizedBox(
              widthFactor: p,
              child: Container(
                height: _denseScript ? 2.5.px : 1.8.px,
                color: _denseScript ? Colors.white : _grey,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _typed(String text, double p, TextStyle style) {
    final chars = text.characters;
    final n = (chars.length * p).floor();
    return Text.rich(TextSpan(
      style: style.copyWith(color: _accent),
      children: [
        TextSpan(text: chars.take(n).toString()),
        TextSpan(text: chars.skip(n).toString(), style: const TextStyle(color: Colors.transparent)),
      ],
    ));
  }
}

// ------------------------------------------------------------------ painters

/// Rows of 8-digit hex groups, faint green, drifting slowly upwards; now and
/// then one row lights up as if read. Darker under the status bar, and fades
/// into [background] at the bottom, where the headline sits.
class _HexPainter extends CustomPainter {
  _HexPainter(this.time, {required this.background}) : super(repaint: time);

  final ValueListenable<double> time;
  final Color background;

  static const double _rowHeight = 24;
  static final List<String> _rows = _makeRows(48);
  static final Map<String, TextPainter> _cache = {};

  static List<String> _makeRows(int n) {
    final r = Random(7);
    String hex() => List.generate(8, (_) => '0123456789abcdef'[r.nextInt(16)]).join();
    return List.generate(n, (_) => List.generate(7, (_) => hex()).join('   '));
  }

  TextPainter _painter(int row, double alpha) {
    return _cache['$row/$alpha'] ??= TextPainter(
      text: TextSpan(
        text: _rows[row],
        style: TextStyle(fontFamily: 'monospace', fontSize: 12, color: _accent.withValues(alpha: alpha)),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRect(Offset.zero & size);
    canvas.drawRect(Offset.zero & size, Paint()..color = background);
    final t = time.value;
    final drift = (t * 9) % (_rowHeight * _rows.length);
    final first = (drift / _rowHeight).floor();
    final offset = drift - first * _rowHeight;
    final visible = (size.height / _rowHeight).ceil() + 1;

    // One row at a time is "read": it brightens and fades over 0.9 s.
    final beat = (t / 0.9).floor();
    final lit = (beat * 2654435761) % visible;
    final litAlpha = 1 - (t / 0.9 - beat);

    for (var i = 0; i < visible; i++) {
      final row = (first + i) % _rows.length;
      final y = i * _rowHeight - offset + 6;
      _painter(row, 0.055).paint(canvas, Offset(-6, y));
      if (i == lit && t > 0) {
        canvas.saveLayer(
          Rect.fromLTWH(0, y - 2, size.width, _rowHeight),
          Paint()..color = Colors.black.withValues(alpha: litAlpha * 0.6),
        );
        _painter(row, 0.45).paint(canvas, Offset(-6, y));
        canvas.restore();
      }
    }

    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            background.withValues(alpha: 0.75),
            background.withValues(alpha: 0.0),
            background.withValues(alpha: 0.0),
            background.withValues(alpha: 0.9),
            background,
          ],
          stops: const [0, 0.09, 0.45, 0.78, 0.9],
        ).createShader(Offset.zero & size),
    );
  }

  @override
  bool shouldRepaint(_HexPainter old) => old.background != background;
}

/// The route of scene 4, with dashes running towards the server, the relays
/// lighting up one by one, and a packet hopping along.
class _TorPainter extends CustomPainter {
  _TorPainter({required this.t, required this.you, required this.server, required this.rtl, required this.scale});

  final double t;
  final String you, server;
  final bool rtl;
  final double scale;

  @override
  void paint(Canvas canvas, Size size) {
    final s = scale;
    final y = 28 * s;
    final margin = 30 * s;
    var xs = List.generate(5, (i) => margin + i * (size.width - 2 * margin) / 4);
    if (rtl) xs = xs.reversed.toList();
    final dir = rtl ? -1.0 : 1.0;

    // Dashes, moving from you towards the server.
    final left = min(xs.first, xs.last), right = max(xs.first, xs.last);
    final dash = Paint()
      ..color = _accent.withValues(alpha: 0.35)
      ..strokeWidth = 2 * s;
    final period = 20 * s;
    final phase = (t * 40 * s * dir) % period;
    for (var x = left - period + phase; x < right; x += period) {
      final a = max(x, left), b = min(x + 12 * s, right);
      if (b > a) canvas.drawLine(Offset(a, y), Offset(b, y), dash);
    }

    for (var i = 0; i < 5; i++) {
      final x = xs[i];
      final end = i == 0 || i == 4;
      final lit = _prog(t, 0.8 + i * 0.15, 0.15);
      final r = (end ? 17 : 12) * s;
      canvas.drawCircle(Offset(x, y), r, Paint()..color = const Color(0xFF060808));
      canvas.drawCircle(
        Offset(x, y),
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5 * s
          ..color = _accent.withValues(alpha: 0.35 + 0.65 * lit),
      );
      if (!end) canvas.drawCircle(Offset(x, y), 4.5 * s, Paint()..color = _accent.withValues(alpha: lit));
      final label = TextPainter(
        text: TextSpan(
          text: i == 0 ? you : (i == 4 ? server : 'tor'),
          style: TextStyle(fontFamily: 'monospace', fontSize: 12.5 * s, color: end ? Colors.white : _accent),
        ),
        textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
      )..layout();
      label.paint(canvas, Offset(x - label.width / 2, y + r + 8 * s));
    }

    // A padlock on "you".
    final lock = TextPainter(
      text: TextSpan(
        text: String.fromCharCode(Icons.lock_rounded.codePoint),
        style: TextStyle(
          fontFamily: Icons.lock_rounded.fontFamily,
          package: Icons.lock_rounded.fontPackage,
          fontSize: 16 * s,
          color: _accent,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    lock.paint(canvas, Offset(xs.first - lock.width / 2, y - lock.height / 2));

    if (t > 1.5) {
      final p = ((t - 1.5) / 1.1) % 1;
      final px = xs.first + (xs.last - xs.first) * p;
      canvas.drawCircle(Offset(px, y), 8 * s, Paint()..color = _accent.withValues(alpha: 0.3));
      canvas.drawCircle(Offset(px, y), 3.5 * s, Paint()..color = Colors.white);
    }
  }

  @override
  bool shouldRepaint(_TorPainter old) => true;
}

/// An invite code (a QR-like pattern, not a real code) with a scan line
/// moving down it; [scan] < 0 hides the line.
class _QrPainter extends CustomPainter {
  _QrPainter({required this.scan});

  final double scan;

  static const int _n = 25;
  static final List<bool> _cells = () {
    final r = Random(42);
    return List.generate(_n * _n, (_) => r.nextDouble() < 0.48);
  }();

  static bool _inFinder(int x, int y) {
    bool box(int ox, int oy) => x >= ox - 1 && x <= ox + 7 && y >= oy - 1 && y <= oy + 7;
    return box(0, 0) || box(_n - 7, 0) || box(0, _n - 7);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final m = size.width / _n;
    final on = Paint()..color = _accent.withValues(alpha: 0.88);
    for (var y = 0; y < _n; y++) {
      for (var x = 0; x < _n; x++) {
        if (_inFinder(x, y) || !_cells[y * _n + x]) continue;
        canvas.drawRect(Rect.fromLTWH(x * m + 0.4, y * m + 0.4, m - 0.8, m - 0.8), on);
      }
    }
    for (final o in [Offset.zero, Offset((_n - 7) * m, 0), Offset(0, (_n - 7) * m)]) {
      canvas.drawRect(
        Rect.fromLTWH(o.dx + m / 2, o.dy + m / 2, 6 * m, 6 * m),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = m
          ..color = _accent.withValues(alpha: 0.88),
      );
      canvas.drawRect(Rect.fromLTWH(o.dx + 2 * m, o.dy + 2 * m, 3 * m, 3 * m), on);
    }
    if (scan >= 0) {
      final y = size.height * scan;
      canvas.drawRect(
        Rect.fromLTWH(-6, y, size.width + 12, 26),
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [_accent.withValues(alpha: 0.22), _accent.withValues(alpha: 0)],
          ).createShader(Rect.fromLTWH(0, y, size.width, 26)),
      );
      canvas.drawRect(Rect.fromLTWH(-6, y - 1.5, size.width + 12, 3), Paint()..color = _accent);
    }
  }

  @override
  bool shouldRepaint(_QrPainter old) => old.scan != scan;
}

/// Rings spreading out from the caller's picture.
class _RingsPainter extends CustomPainter {
  _RingsPainter({required this.t, required this.center, required this.inner});

  final double t;
  final Offset center;
  final double inner;

  @override
  void paint(Canvas canvas, Size size) {
    for (var j = 0; j < 3; j++) {
      final p = (t * 0.8 + j / 3) % 1;
      canvas.drawCircle(
        center,
        inner + 46 * p * (inner / 39),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = _accent.withValues(alpha: 0.6 * (1 - p)),
      );
    }
  }

  @override
  bool shouldRepaint(_RingsPainter old) => old.t != t;
}

// -------------------------------------------------------------------- pieces

/// What the server holds for one message: a Nostr event whose content is
/// ciphertext. The content keeps changing, a few characters at a time.
class _CipherCard extends StatelessWidget {
  const _CipherCard({required this.clock});

  final double clock;

  static const _b64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  static const _lineLength = 30;
  static const _lines = 4;

  static String _content(int tick) {
    // Each character changes on its own clock, so the text shimmers rather
    // than flips.
    final buf = StringBuffer();
    for (var i = 0; i < _lineLength * _lines; i++) {
      final epoch = (tick + i * 7) ~/ (5 + i % 9);
      final h = (i * 73856093) ^ (epoch * 19349663);
      buf.write(_b64[h.abs() % 64]);
    }
    return buf.toString();
  }

  @override
  Widget build(BuildContext context) {
    final mono = TextStyle(
      fontFamily: 'monospace',
      fontSize: 12.5,
      height: 1.55,
      color: Colors.white.withValues(alpha: 0.82),
    );
    const key = TextStyle(color: Color(0xFFB8C4BE));
    const green = TextStyle(color: _accent);
    final c = _content((clock * 12).floor());
    final lines = [
      for (var i = 0; i < _lines; i++) c.substring(i * _lineLength, (i + 1) * _lineLength),
    ];
    return Directionality(
      textDirection: TextDirection.ltr,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 12, 18, 12),
          decoration: BoxDecoration(
            color: const Color(0xFF0A0F0E).withValues(alpha: 0.94),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: _accent.withValues(alpha: 0.35), width: 1.2),
          ),
          child: Text.rich(
            TextSpan(
              style: mono,
              children: [
                const TextSpan(text: '{\n'),
                const TextSpan(text: '  "kind": ', style: key),
                const TextSpan(text: '445,\n'),
                const TextSpan(text: '  "pubkey": ', style: key),
                const TextSpan(text: '"64e281f5e6cc…431926",\n'),
                const TextSpan(text: '  "content": ', style: key),
                TextSpan(text: '"${lines[0]}\n', style: green),
                for (var i = 1; i < _lines; i++)
                  TextSpan(text: '     ${lines[i]}${i == _lines - 1 ? '",' : ''}\n', style: green),
                const TextSpan(text: '  "sig": ', style: key),
                const TextSpan(text: '"1a9e3cc19295252ffe…"\n'),
                const TextSpan(text: '}'),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// While [amount] > 0: a few horizontal bands of [child] shifted sideways,
/// and thin green bars across it.
class _Glitch extends StatelessWidget {
  const _Glitch({required this.amount, required this.seed, required this.child});

  final double amount;
  final int seed;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (amount <= 0.02) return child;
    final r = Random(seed);
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Opacity(opacity: 0.6 + 0.4 * (1 - amount), child: child),
        for (var i = 0; i < 4; i++)
          Positioned.fill(
            child: ClipRect(
              clipper: _Band(r.nextDouble(), 0.06 + r.nextDouble() * 0.2 * amount),
              child: Transform.translate(
                offset: Offset((r.nextDouble() - 0.5) * 40 * amount, 0),
                child: child,
              ),
            ),
          ),
        for (var i = 0; i < 2; i++)
          Positioned(
            left: -24,
            right: -24,
            top: r.nextDouble() * 70,
            child: Container(
              height: 2 + r.nextDouble() * 4,
              color: _accent.withValues(alpha: 0.35 * amount),
            ),
          ),
      ],
    );
  }
}

class _Band extends CustomClipper<Rect> {
  _Band(this.top, this.height);

  final double top, height;

  @override
  Rect getClip(Size size) => Rect.fromLTWH(-40, size.height * top, size.width + 80, size.height * height);

  @override
  bool shouldReclip(_Band old) => old.top != top || old.height != height;
}
