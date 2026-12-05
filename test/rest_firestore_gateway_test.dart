import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:advanced_todo/services/firestore/rest_firestore_gateway.dart';

http.Response _doc(String value) => http.Response(
  jsonEncode({
    'fields': {
      'v': {'stringValue': value},
    },
  }),
  200,
);

RestFirestoreGateway _gateway(MockClient client) => RestFirestoreGateway(
  projectId: 'p',
  idTokenProvider: () async => 'tok',
  client: client,
  pollInterval: const Duration(milliseconds: 10),
);

Future<void> _wait([int ms = 80]) =>
    Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  test('emits only when the document changes', () async {
    var n = 0;
    final gateway = _gateway(
      MockClient((req) async => _doc(++n >= 3 ? 'b' : 'a')),
    );
    final values = <Object?>[];
    final sub = gateway.watchDocument('users/u').listen(values.add);
    await _wait();
    await sub.cancel();
    expect(values, [
      {'v': 'a'},
      {'v': 'b'},
    ]);
    gateway.dispose();
  });

  test('a failing first fetch errors immediately', () async {
    final gateway = _gateway(
      MockClient((req) async => http.Response('{}', 503)),
    );
    final errors = <Object>[];
    final sub = gateway
        .watchDocument('users/u')
        .listen((_) {}, onError: errors.add);
    await _wait(30);
    await sub.cancel();
    expect(errors, isNotEmpty);
    gateway.dispose();
  });

  test('a single blip is retried silently', () async {
    var n = 0;
    final gateway = _gateway(
      MockClient(
        (req) async => ++n == 2 ? http.Response('{}', 503) : _doc('a'),
      ),
    );
    final errors = <Object>[];
    final sub = gateway
        .watchDocument('users/u')
        .listen((_) {}, onError: errors.add);
    await _wait();
    await sub.cancel();
    expect(errors, isEmpty);
    gateway.dispose();
  });

  test('a persistent outage after a good fetch reaches the listener', () async {
    var n = 0;
    final gateway = _gateway(
      MockClient(
        (req) async => ++n == 1 ? _doc('a') : http.Response('{}', 503),
      ),
    );
    final errors = <Object>[];
    final sub = gateway
        .watchDocument('users/u')
        .listen((_) {}, onError: errors.add);
    await _wait(150);
    await sub.cancel();
    expect(errors, hasLength(1)); // reported once per outage, not per poll
    gateway.dispose();
  });

  test('polling pauses while backgrounded and resumes with a fetch', () async {
    var calls = 0;
    final gateway = _gateway(
      MockClient((req) async {
        calls++;
        return _doc('a');
      }),
    );
    final sub = gateway.watchDocument('users/u').listen((_) {});
    await _wait(40);

    gateway.setPollingActive(false);
    await _wait(30); // let an in-flight poll finish
    final frozen = calls;
    await _wait(80);
    expect(calls, frozen);

    gateway.setPollingActive(true);
    await _wait(40);
    expect(calls, greaterThan(frozen));
    await sub.cancel();
    gateway.dispose();
  });

  test('cancelling the subscription stops the polling', () async {
    var calls = 0;
    final gateway = _gateway(
      MockClient((req) async {
        calls++;
        return _doc('a');
      }),
    );
    final sub = gateway.watchDocument('users/u').listen((_) {});
    await _wait(40);
    await sub.cancel();
    await _wait(30);
    final stopped = calls;
    await _wait(60);
    expect(calls, stopped);
    gateway.dispose();
  });
}
