import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:form_mobile/repository/auth_repository.dart';
import 'package:form_mobile/services/form_api.dart';
import 'package:form_mobile/services/session_store.dart';
import 'package:passkeys/authenticator.dart';
import 'package:passkeys/types.dart';

class AuthApi extends FormApi {
  AuthApi() : super(Dio());

  final calls = <(String, String, Map<String, dynamic>?)>[];

  @override
  Future<Map<String, dynamic>> request(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? data,
  }) async {
    calls.add((method, path, data));
    if (path == 'v1/auth/passkey/sign-in/options') {
      return {
        'challengeId': 'challenge-1',
        'options': {'challenge': 'Y2hhbGxlbmdl', 'rpId': 'form.example'},
      };
    }
    if (path == 'v1/auth/dev' || path == 'v1/auth/passkey/sign-in') {
      return {
        'session': {'nativeToken': 'token-' * 8},
      };
    }
    return const {};
  }
}

class FakePasskeys extends Fake implements PasskeyAuthenticator {
  FakePasskeys({this.cancel = false});

  final bool cancel;
  AuthenticateRequestType? request;

  @override
  Future<AuthenticateResponseType> authenticate(
    AuthenticateRequestType request,
  ) async {
    this.request = request;
    if (cancel) throw PasskeyAuthCancelledException();
    return const AuthenticateResponseType(
      id: 'cred',
      rawId: 'cred',
      clientDataJSON: 'data',
      authenticatorData: 'auth',
      signature: 'sig',
      userHandle: 'user',
    );
  }
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test('dev sign-in stores the token and survives a restart', () async {
    final api = AuthApi();
    final repository = AuthRepository(api, SessionStore());
    await repository.signInForDevelopment('dev@form.local');

    expect(api.calls.single.$3, {
      'email': 'dev@form.local',
      'transport': 'token',
    });
    expect(repository.isSignedIn, isTrue);
    final restarted = SessionStore();
    await restarted.load();
    expect(restarted.token, 'token-' * 8);
  });

  test('deleting the account drops the local token', () async {
    final sessions = SessionStore();
    final repository = AuthRepository(AuthApi(), sessions);
    await repository.signInForDevelopment('dev@form.local');
    await repository.deleteAccount();

    expect(repository.isSignedIn, isFalse);
    await sessions.load();
    expect(sessions.token, isNull);
  });

  test('passkey sign-in answers the server challenge with the device '
      'passkey', () async {
    final api = AuthApi();
    final passkeys = FakePasskeys();
    final repository = AuthRepository(
      api,
      SessionStore(),
      passkeys: passkeys,
    );
    await repository.signInWithPasskey();

    expect(passkeys.request?.relyingPartyId, 'form.example');
    expect(passkeys.request?.challenge, 'Y2hhbGxlbmdl');
    final (method, path, body) = api.calls.last;
    expect((method, path), ('POST', 'v1/auth/passkey/sign-in'));
    expect(body?['challengeId'], 'challenge-1');
    expect((body?['response'] as Map)['id'], 'cred');
    expect(repository.isSignedIn, isTrue);
  });

  test('closing the passkey sheet is a cancellation, not a failure', () async {
    final api = AuthApi();
    final repository = AuthRepository(
      api,
      SessionStore(),
      passkeys: FakePasskeys(cancel: true),
    );

    await expectLater(
      repository.signInWithPasskey(),
      throwsA(isA<SignInCancelled>()),
    );
    expect(api.calls.map((call) => call.$2), [
      'v1/auth/passkey/sign-in/options',
    ]);
    expect(repository.isSignedIn, isFalse);
  });
}
