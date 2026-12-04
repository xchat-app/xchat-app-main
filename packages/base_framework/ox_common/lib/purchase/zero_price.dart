/// [price] (a price as Google Play formats it, e.g. "$59.99", "59,99 €",
/// "IQD 78,600", "٥٩٫٩٩ US$") with its amount replaced by zero, in the same
/// currency and digits: "$0", "0 €", "IQD 0", "٠ US$". For the "today" row of
/// the free-trial timeline. Returns [price] unchanged if it has no digits.
String zeroPriceLike(String price) {
  // Western, Arabic-Indic and Persian digits; an amount may hold grouping
  // and decimal separators (incl. narrow/no-break spaces and Arabic ones)
  // between digits.
  const digit = r'0-9٠-٩۰-۹';
  final amount = RegExp('[$digit](?:[$digit.,٫٬   \']*[$digit])?');
  final match = amount.firstMatch(price);
  if (match == null) return price;
  final digits = match.group(0)!;
  final zero = RegExp(r'[٠-٩]').hasMatch(digits)
      ? '٠'
      : RegExp(r'[۰-۹]').hasMatch(digits)
          ? '۰'
          : '0';
  return price.replaceRange(match.start, match.end, zero);
}
