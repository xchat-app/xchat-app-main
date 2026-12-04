import 'login_models.dart';

/// What kind of circle an account is in, for usage stats only: a kind, never
/// which circle.
///
/// - `none`: no circle at all.
/// - `free`: only relays we don't run (a public relay, or one typed in).
/// - `paid_member`: in a Private Circle someone else pays for.
/// - `paid_owner`: pays (or paid) for a Private Circle. An expired one still
///   counts; the app doesn't know it has expired until it connects.
String circleKindOf(String? pubkey, List<Circle> circles) {
  if (pubkey == null || pubkey.isEmpty || circles.isEmpty) return 'none';
  final paid = circles.where((c) => c.isPaidRelay).toList();
  if (paid.isEmpty) return 'free';
  final me = pubkey.toLowerCase();
  final owns = paid.any((c) => (c.ownerPubkey ?? '').toLowerCase() == me);
  return owns ? 'paid_owner' : 'paid_member';
}
