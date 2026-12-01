import 'package:chatcore/chat-core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ox_common/login/account_models.dart';
import 'package:ox_common/purchase/purchase_service.dart';

void main() {
  // Two logins of one new key at once (a double tap on the profile page)
  // each encrypted it under their own password; the stored pair could end up
  // mismatched, and the relay then rejected the payment's signature.
  final key = Account.generateNewKeychain();
  final other = Account.generateNewKeychain();
  // The stored copy read back with a password it was not encrypted under.
  final misdecrypted = AccountHelperEx.getPrivateKey(key.private, 'some-other-password');

  test('a wrong password decrypts to some other key without any error', () {
    expect(misdecrypted, hasLength(64));
    expect(misdecrypted, isNot(key.private));
  });

  test('signs with the key that belongs to the account', () {
    expect(PurchaseService.signingKeyFor(key.public, [key.private]), key.private);
    expect(PurchaseService.signingKeyFor(key.public, [misdecrypted, key.private]), key.private);
    expect(PurchaseService.signingKeyFor(key.public, [other.private, key.private]), key.private);
    expect(PurchaseService.signingKeyFor(key.public.toUpperCase(), [key.private]), key.private);
  });

  test('no matching key means no signature at all', () {
    expect(PurchaseService.signingKeyFor(key.public, [misdecrypted]), isNull);
    expect(PurchaseService.signingKeyFor(key.public, [other.private]), isNull);
    expect(PurchaseService.signingKeyFor(key.public, ['not-a-key']), isNull);
    expect(PurchaseService.signingKeyFor(key.public, []), isNull);
  });
}
