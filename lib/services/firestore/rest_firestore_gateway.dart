import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'firestore_gateway.dart';
import 'firestore_value_codec.dart';

/// [FirestoreGateway] backed by the Firestore REST API, for platforms
/// without a native SDK (Linux desktop). Pure Dart. Watch methods poll,
/// emitting only when data changes; interval kept modest to stay well
/// inside the free tier (see docs/architecture.md).
class RestFirestoreGateway implements FirestoreGateway {
  RestFirestoreGateway({
    required this.projectId,
    required this.idTokenProvider,
    http.Client? client,
    this.pollInterval = const Duration(seconds: 10),
  }) : _http = client ?? http.Client();

  final String projectId;

  /// Releases the HTTP client.
  void dispose() => _http.close();

  /// Supplies a fresh Firebase ID token (AuthRepository.getIdToken).
  final Future<String?> Function() idTokenProvider;

  final http.Client _http;
  final Duration pollInterval;

  String get _base =>
      'https://firestore.googleapis.com/v1/projects/$projectId/databases/(default)/documents';

  Future<Map<String, String>> _headers() async {
    final token = await idTokenProvider();
    if (token == null) {
      throw const FirestoreGatewayException('Not signed in', statusCode: 401);
    }
    return {
      'Authorization': 'Bearer $token',
      'Content-Type': 'application/json',
    };
  }

  @override
  Future<Map<String, dynamic>?> getDocument(String path) async {
    final res = await _http.get(
      Uri.parse('$_base/$path'),
      headers: await _headers(),
    );
    if (res.statusCode == 404) return null;
    _check(res);
    final doc = jsonDecode(res.body) as Map<String, dynamic>;
    return decodeFields((doc['fields'] as Map?)?.cast<String, dynamic>());
  }

  @override
  Future<void> setDocument(
    String path,
    Map<String, dynamic> data, {
    bool merge = false,
  }) async {
    var uri = Uri.parse('$_base/$path');
    if (merge) {
      uri = uri.replace(
        queryParameters: {'updateMask.fieldPaths': data.keys.toList()},
      );
    }
    final res = await _http.patch(
      uri,
      headers: await _headers(),
      body: jsonEncode({'fields': encodeFields(data)}),
    );
    _check(res);
  }

  @override
  Future<void> deleteDocument(String path) async {
    final res = await _http.delete(
      Uri.parse('$_base/$path'),
      headers: await _headers(),
    );
    _check(res);
  }

  @override
  Future<List<DocRecord>> getCollection(String path) async {
    final records = <DocRecord>[];
    String? pageToken;
    do {
      final uri = Uri.parse(
        '$_base/$path',
      ).replace(queryParameters: {'pageSize': '300', 'pageToken': ?pageToken});
      final res = await _http.get(uri, headers: await _headers());
      _check(res);
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      for (final doc in (body['documents'] as List? ?? [])) {
        final map = (doc as Map).cast<String, dynamic>();
        final name = map['name'] as String;
        records.add((
          id: name.substring(name.lastIndexOf('/') + 1),
          data: decodeFields((map['fields'] as Map?)?.cast<String, dynamic>()),
        ));
      }
      pageToken = body['nextPageToken'] as String?;
    } while (pageToken != null);
    return records;
  }

  @override
  Stream<Map<String, dynamic>?> watchDocument(String path) =>
      _poll(() => getDocument(path));

  @override
  Stream<List<DocRecord>> watchCollection(String path) =>
      _poll(() => getCollection(path));

  /// Pauses or resumes every watch loop. The app pauses polling while it is
  /// in the background: nobody is looking, and each poll costs a billable
  /// read. Resuming fetches straight away.
  void setPollingActive(bool active) {
    if (_pollingActive == active) return;
    _pollingActive = active;
    if (active) {
      final waiting = _resumeSignal;
      _resumeSignal = Completer<void>();
      waiting.complete();
    }
  }

  bool _pollingActive = true;
  Completer<void> _resumeSignal = Completer<void>();

  /// Consecutive failed polls before the stream reports an error. One blip
  /// is retried silently; a persistent outage or expired session must not
  /// hide behind stale data forever.
  static const _errorAfterFailures = 3;

  /// Emits the first fetch immediately, then re-fetches on [pollInterval],
  /// emitting only when the payload actually changed. A failing first fetch
  /// errors at once; later failures error after [_errorAfterFailures] in a
  /// row (the stream keeps polling, and the next success clears the error).
  Stream<T> _poll<T>(Future<T> Function() fetch) {
    late final StreamController<T> controller;
    var listening = false;

    Future<void> loop() async {
      String? lastJson;
      var failures = 0;
      var first = true;
      while (listening) {
        if (!_pollingActive) {
          await _resumeSignal.future;
          continue;
        }
        try {
          final value = await fetch();
          if (!listening) return;
          failures = 0;
          final asJson = jsonEncode(value, toEncodable: _jsonFallback);
          if (asJson != lastJson) {
            lastJson = asJson;
            controller.add(value);
          }
        } catch (e) {
          if (!listening) return;
          failures++;
          if (first || failures == _errorAfterFailures) {
            controller.addError(e);
            // Re-emit on recovery even if the data is unchanged, so a
            // listener showing the error clears it.
            lastJson = null;
          }
        }
        first = false;
        await Future<void>.delayed(pollInterval);
      }
    }

    controller = StreamController<T>(
      onListen: () {
        listening = true;
        unawaited(loop());
      },
      onCancel: () => listening = false,
    );
    return controller.stream;
  }

  static Object? _jsonFallback(Object? value) => switch (value) {
    DateTime t => t.toIso8601String(),
    (:final String id, :final Map<String, dynamic> data) => {
      'id': id,
      'data': data,
    },
    _ => value.toString(),
  };

  void _check(http.Response res) {
    if (res.statusCode >= 200 && res.statusCode < 300) return;
    String message = res.body;
    try {
      final body = jsonDecode(res.body);
      message = ((body as Map)['error'] as Map)['message'] as String;
    } catch (_) {}
    throw FirestoreGatewayException(message, statusCode: res.statusCode);
  }
}
