import 'dart:typed_data';

import 'package:convert/convert.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nostr_core_dart/nostr.dart';
import 'package:ox_common/purchase/purchase_service.dart';

void main() {
  // Two logins of one new key at once (a double tap on the profile page)
  // each encrypted it under their own password; the stored pair could end up
  // mismatched, and the relay then rejected the payment's signature.
  final key = Keychain.generate();
  final rightPassword = 'password-1';
  final wrongPassword = 'password-2';
  final encrypted = hex.encode(encryptPrivateKey(Uint8List.fromList(hex.decode(key.private)), rightPassword));
  final misdecrypted = hex.encode(decryptPrivateKey(Uint8List.fromList(hex.decode(encrypted)), wrongPassword));

  test('a wrong password decrypts to some other key without any error', () {
    expect(misdecrypted, hasLength(64));
    expect(misdecrypted, isNot(key.private));
  });

  test('signs with the key that belongs to the account', () {
    expect(PurchaseService.signingKeyFor(key.public, [key.private]), key.private);
    expect(PurchaseService.signingKeyFor(key.public, [misdecrypted, key.private]), key.private);
    expect(PurchaseService.signingKeyFor(key.public.toUpperCase(), [key.private]), key.private);
  });

  test('no matching key means no signature at all', () {
    expect(PurchaseService.signingKeyFor(key.public, [misdecrypted]), isNull);
    expect(PurchaseService.signingKeyFor(key.public, ['not-a-key']), isNull);
    expect(PurchaseService.signingKeyFor(key.public, []), isNull);
  });
}
