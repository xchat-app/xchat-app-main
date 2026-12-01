import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ox_login/controller/onboarding_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a second tap while logging in shares the first login', () async {
    final controller = OnboardingController(isCreateNewAccount: true);
    final gate = Completer<bool>();
    var logins = 0;
    controller.loginAction = () {
      logins++;
      return gate.future;
    };

    final first = controller.invokeLoginAction();
    final second = controller.invokeLoginAction();
    gate.complete(true);

    expect((await first).success, isTrue);
    expect((await second).success, isTrue);
    expect(logins, 1);
  });

  test('a failed login can be tried again', () async {
    final controller = OnboardingController(isCreateNewAccount: true);
    var logins = 0;
    controller.loginAction = () async {
      logins++;
      return logins > 1;
    };

    expect((await controller.invokeLoginAction()).success, isFalse);
    expect((await controller.invokeLoginAction()).success, isTrue);
    expect(logins, 2);
  });
}
