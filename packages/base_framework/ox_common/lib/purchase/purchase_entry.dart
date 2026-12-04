/// Which way someone came to buy a Private Circle, sent as `entry` with the
/// plan-size, paywall and purchase events so each way in can be counted.
///
/// A new account comes through onboarding (`onboarding`). An account that
/// already exists comes through one of:
/// - `call`: the "needs a call server" prompt in a free circle;
/// - `invite`: the line under the invite QR code in a free circle;
/// - `menu`: "Get Private Circle" under the circles in the side drawer;
/// - `add_circle`: "Get Private Circle" on the Add Circle page;
/// - `change_plan`: a circle's settings.
///
/// Each of those sets it before opening the Private Circle page, so it is
/// whatever was tapped last.
class PurchaseEntry {
  PurchaseEntry._();

  static String _current = 'other';

  static void set(String entry) => _current = entry;

  /// The value to send; [onboarding] when the page belongs to a new
  /// account's onboarding (it has an onboarding controller).
  static String label({required bool onboarding}) => onboarding ? 'onboarding' : _current;
}
