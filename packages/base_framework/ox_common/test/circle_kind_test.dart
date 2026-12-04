import 'package:flutter_test/flutter_test.dart';
import 'package:ox_common/login/circle_kind.dart';
import 'package:ox_common/login/login_models.dart';
import 'package:ox_common/purchase/purchase_entry.dart';

void main() {
  const me = 'aa11';
  Circle free() => Circle(name: 'Friends', relayUrl: 'wss://nos.lol');
  Circle paid({String? owner}) =>
      Circle(name: 'Family', relayUrl: 'wss://relay.xchat.chat/abc123', ownerPubkey: owner);

  group('circleKindOf', () {
    test('no account or no circle is none', () {
      expect(circleKindOf(null, [free()]), 'none');
      expect(circleKindOf('', [free()]), 'none');
      expect(circleKindOf(me, []), 'none');
    });

    test('only relays we do not run is free', () {
      expect(circleKindOf(me, [free(), Circle(name: 'x', relayUrl: 'wss://relay.damus.io')]), 'free');
    });

    test('in a Private Circle someone else bought is paid_member', () {
      expect(circleKindOf(me, [free(), paid(owner: 'bb22')]), 'paid_member');
      expect(circleKindOf(me, [paid()]), 'paid_member');
    });

    test('owning a Private Circle is paid_owner, whatever else', () {
      expect(circleKindOf(me, [free(), paid(owner: 'bb22'), paid(owner: me)]), 'paid_owner');
      expect(circleKindOf(me, [paid(owner: 'AA11')]), 'paid_owner');
    });
  });

  group('PurchaseEntry', () {
    test('onboarding wins; otherwise the last entry tapped', () {
      PurchaseEntry.set('menu');
      expect(PurchaseEntry.label(onboarding: true), 'onboarding');
      expect(PurchaseEntry.label(onboarding: false), 'menu');
      PurchaseEntry.set('call');
      expect(PurchaseEntry.label(onboarding: false), 'call');
    });
  });
}
