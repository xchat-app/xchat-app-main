import 'package:flutter_test/flutter_test.dart';
import 'package:ox_common/purchase/zero_price.dart';

void main() {
  test('keeps the currency, replaces the amount with zero', () {
    expect(zeroPriceLike(r'$59.99'), r'$0');
    expect(zeroPriceLike('US\$59.99'), 'US\$0');
    expect(zeroPriceLike('59,99 €'), '0 €');
    expect(zeroPriceLike('IQD 78,600'), 'IQD 0');
    expect(zeroPriceLike('₹6,500.00'), '₹0');
    expect(zeroPriceLike('Rp 1.299.000'), 'Rp 0');
    expect(zeroPriceLike('CHF 1\'299.00'), 'CHF 0');
  });

  test('Arabic-Indic and Persian digits stay in their script', () {
    expect(zeroPriceLike('٥٩٫٩٩ US\$'), '٠ US\$');
    expect(zeroPriceLike('۱۶۸۰۰ ریال'), '۰ ریال');
  });

  test('no digits: unchanged', () {
    expect(zeroPriceLike('Free'), 'Free');
  });
}
