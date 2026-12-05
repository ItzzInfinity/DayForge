import 'dart:convert';
import 'dart:io' show SocketException;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:advanced_todo/features/auth/data/rest_auth_repository.dart';
import 'package:advanced_todo/features/auth/domain/auth_repository.dart';

const _session = '{"uid":"u1","email":"a@b.com","refreshToken":"r0"}';

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

Future<RestAuthRepository> _signedIn(MockClient client) async {
  SharedPreferences.setMockInitialValues({'rest_auth_session_v1': _session});
  return RestAuthRepository(apiKey: 'k', client: client);
}

void main() {
  test('simultaneous callers share one token refresh', () async {
    var posts = 0;
    final repo = await _signedIn(
      MockClient((req) async {
        posts++;
        await Future<void>.delayed(const Duration(milliseconds: 20));
        return _json({
          'id_token': 'tok',
          'refresh_token': 'r0',
          'expires_in': '3600',
        });
      }),
    );

    final tokens = await Future.wait([
      repo.getIdToken(),
      repo.getIdToken(),
      repo.getIdToken(),
    ]);

    expect(tokens, ['tok', 'tok', 'tok']);
    expect(posts, 1);
    repo.dispose();
  });

  test('a rotated refresh token is saved for the next launch', () async {
    final repo = await _signedIn(
      MockClient(
        (req) async => _json({
          'id_token': 'tok',
          'refresh_token': 'r1-rotated',
          'expires_in': '3600',
        }),
      ),
    );

    await repo.getIdToken();

    final prefs = await SharedPreferences.getInstance();
    final saved =
        jsonDecode(prefs.getString('rest_auth_session_v1')!)
            as Map<String, dynamic>;
    expect(saved['refreshToken'], 'r1-rotated');
    expect(saved['uid'], 'u1');
    repo.dispose();
  });

  test('a revoked refresh token signs the user out', () async {
    final repo = await _signedIn(
      MockClient(
        (req) async => _json({
          'error': {'message': 'INVALID_REFRESH_TOKEN'},
        }, 400),
      ),
    );
    final states = <Object?>[];
    final sub = repo.authStateChanges().listen(states.add);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(await repo.getIdToken(), isNull);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(repo.currentUser, isNull);
    expect(states.last, isNull); // the app is told, not left looping on 401s
    expect(
      (await SharedPreferences.getInstance()).getString('rest_auth_session_v1'),
      isNull,
    );
    await sub.cancel();
    repo.dispose();
  });

  test('a server hiccup on refresh keeps the session', () async {
    final repo = await _signedIn(
      MockClient((req) async => http.Response('<html>502</html>', 502)),
    );

    await expectLater(repo.getIdToken(), throwsA(isA<AuthException>()));

    expect(repo.currentUser, isNotNull);
    repo.dispose();
  });

  test(
    'a non-JSON sign-in response is an AuthException, not a crash',
    () async {
      SharedPreferences.setMockInitialValues({});
      final repo = RestAuthRepository(
        apiKey: 'k',
        client: MockClient(
          (req) async => http.Response('<html>proxy</html>', 502),
        ),
      );

      await expectLater(
        repo.signIn(email: 'a@b.com', password: 'secret1'),
        throwsA(isA<AuthException>()),
      );
      repo.dispose();
    },
  );

  test('offline sign-in says so', () async {
    SharedPreferences.setMockInitialValues({});
    final repo = RestAuthRepository(
      apiKey: 'k',
      client: MockClient((req) async => throw const SocketException('down')),
    );

    await expectLater(
      repo.signIn(email: 'a@b.com', password: 'secret1'),
      throwsA(
        isA<AuthException>().having(
          (e) => e.message,
          'message',
          contains('No connection'),
        ),
      ),
    );
    repo.dispose();
  });

  test('a corrupt saved session is discarded', () async {
    SharedPreferences.setMockInitialValues({
      'rest_auth_session_v1': 'not json',
    });
    final repo = RestAuthRepository(
      apiKey: 'k',
      client: MockClient((req) async => _json({})),
    );

    expect(await repo.getIdToken(), isNull);
    expect(repo.currentUser, isNull);
    repo.dispose();
  });
}
