// Fixed words that say where a purchase stopped, for usage stats
// (`purchase_failed.step` / `.detail`). They never carry message text,
// keys, relay addresses or circle data.

/// The step a failed purchase stopped at.
enum PurchaseStep {
  /// The same product was already being bought (an earlier tap is still
  /// waiting).
  inProgress('in_progress'),

  /// Play billing isn't usable on this device or account.
  storeUnavailable('store_unavailable'),

  /// Asking Play for the product failed.
  queryFailed('query_failed'),

  /// Play returned no product: not sold in this country, or not set up.
  productNotFound('product_not_found'),

  /// Play refused to open its purchase sheet.
  launchFailed('launch_failed'),

  /// No answer from Play within the purchase timeout.
  timeout('timeout'),

  /// Play reported an error for the purchase; the detail is the
  /// BillingResponse name.
  billingError('billing_error'),

  /// Play took the payment or started the trial, but the relay didn't
  /// confirm it or the new circle couldn't be joined.
  verifyFailed('verify_failed'),

  /// The billing plugin threw while starting the purchase.
  platformException('platform_exception'),

  /// Something else threw while starting the purchase.
  unexpected('unexpected');

  const PurchaseStep(this.key);

  /// The value sent with `purchase_failed`.
  final String key;
}

final _identifier = RegExp(r'^[A-Za-z_$][A-Za-z0-9_$.-]*$');

/// [raw] cut down to a bare identifier, such as an enum value
/// ("BillingResponse.itemUnavailable" → "itemUnavailable") or an exception
/// class ("java.lang.IllegalStateException: …" → "IllegalStateException").
/// Null when [raw] is free text, so no message ever reaches the stats.
String? purchaseStatWord(String? raw) {
  if (raw == null) return null;
  var word = raw.trim();
  // "Type: message" is how exceptions print; a bare ":" (an address) is not.
  final colon = word.indexOf(': ');
  if (colon >= 0) word = word.substring(0, colon).trim();
  if (word.isEmpty || word.length > 80 || !_identifier.hasMatch(word)) return null;
  word = word.split('.').last;
  if (word.isEmpty || word.length > 40) return null;
  return word;
}
