import 'dart:async';
import 'dart:convert';
import 'dart:io' show SocketException;

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../domain/app_user.dart';
import '../domain/auth_repository.dart';

/// Auth via the Firebase Auth REST API, for platforms without a native
/// Firebase SDK (Linux desktop). Same Firebase project and users as the
/// native implementation; the session is persisted in SharedPreferences.
class RestAuthRepository implements AuthRepository {
  RestAuthRepository({required this.apiKey, http.Client? client})
    : _http = client ?? http.Client();

  final String apiKey;
  final http.Client _http;

  final _controller = StreamController<AppUser?>.broadcast();
  AppUser? _current;
  String? _idToken;
  String? _refreshToken;
  DateTime _expiry = DateTime.fromMillisecondsSinceEpoch(0);
  Future<void>? _restoring;

  static const _prefsKey = 'rest_auth_session_v1';

  static const _offlineMessage =
      'No connection. Check your internet and retry.';

  /// Releases the HTTP client and the auth-state stream.
  void dispose() {
    _http.close();
    _controller.close();
  }

  /// Sends a request and decodes its JSON body. Network failures become an
  /// [AuthException] a user can act on, and a non-JSON body (a proxy's HTML
  /// error page, say) decodes to an empty map instead of throwing
  /// FormatException — callers judge by status code.
  Future<({int status, Map<String, dynamic> body})> _send(
    Future<http.Response> Function() request,
  ) async {
    final http.Response res;
    try {
      res = await request().timeout(const Duration(seconds: 20));
    } on SocketException {
      throw const AuthException(_offlineMessage);
    } on http.ClientException {
      throw const AuthException(_offlineMessage);
    } on TimeoutException {
      throw const AuthException(_offlineMessage);
    }
    Map<String, dynamic> body;
    try {
      final decoded = jsonDecode(res.body);
      body = decoded is Map<String, dynamic> ? decoded : <String, dynamic>{};
    } on FormatException {
      body = <String, dynamic>{};
    }
    return (status: res.statusCode, body: body);
  }

  @override
  AppUser? get currentUser => _current;

  @override
  Stream<AppUser?> authStateChanges() async* {
    await _restoreSession();
    yield _current;
    yield* _controller.stream;
  }

  Future<void> _restoreSession() {
    return _restoring ??= () async {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      if (raw == null) return;
      final Map<String, dynamic> data;
      try {
        data = jsonDecode(raw) as Map<String, dynamic>;
      } catch (_) {
        // A corrupt saved session is the same as none: sign in again.
        await prefs.remove(_prefsKey);
        return;
      }
      final refreshToken = data['refreshToken'] as String?;
      final uid = data['uid'] as String?;
      if (refreshToken == null || uid == null) return;
      _refreshToken = refreshToken;
      _current = AppUser(uid: uid, email: data['email'] as String? ?? '');
    }();
  }

  @override
  Future<AppUser> signIn({required String email, required String password}) =>
      _authenticate('signInWithPassword', email, password);

  @override
  Future<AppUser> signUp({required String email, required String password}) =>
      _authenticate('signUp', email, password);

  @override
  Future<void> sendPasswordReset(String email) async {
    final res = await _send(
      () => _http.post(
        Uri.parse(
          'https://identitytoolkit.googleapis.com/v1/'
          'accounts:sendOobCode?key=$apiKey',
        ),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'requestType': 'PASSWORD_RESET', 'email': email}),
      ),
    );
    if (res.status == 200) return;
    final code =
        ((res.body['error'] as Map?)?['message'] as String? ?? 'UNKNOWN')
            .split(' ')
            .first;
    // Unknown addresses stay silent (see AuthRepository.sendPasswordReset).
    if (code == 'EMAIL_NOT_FOUND') return;
    throw AuthException(_friendlyMessage(code));
  }

  Future<AppUser> _authenticate(
    String endpoint,
    String email,
    String password,
  ) async {
    final res = await _send(
      () => _http.post(
        Uri.parse(
          'https://identitytoolkit.googleapis.com/v1/accounts:$endpoint?key=$apiKey',
        ),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'email': email,
          'password': password,
          'returnSecureToken': true,
        }),
      ),
    );
    final data = res.body;
    if (res.status != 200) {
      final code = (data['error'] as Map?)?['message'] as String? ?? 'UNKNOWN';
      throw AuthException(_friendlyMessage(code));
    }
    final uid = data['localId'];
    final idToken = data['idToken'];
    final refreshToken = data['refreshToken'];
    if (uid is! String || idToken is! String || refreshToken is! String) {
      throw const AuthException('Authentication failed (bad response).');
    }
    await _setSession(
      uid: uid,
      email: data['email'] as String? ?? email,
      idToken: idToken,
      refreshToken: refreshToken,
      expiresInSeconds: int.tryParse('${data['expiresIn']}') ?? 3600,
    );
    return _current!;
  }

  Future<void> _setSession({
    required String uid,
    required String email,
    required String idToken,
    required String refreshToken,
    required int expiresInSeconds,
  }) async {
    _current = AppUser(uid: uid, email: email);
    _idToken = idToken;
    _refreshToken = refreshToken;
    // Refresh a minute early so callers never hold an expired token.
    _expiry = DateTime.now().add(Duration(seconds: expiresInSeconds - 60));
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _prefsKey,
      jsonEncode({'uid': uid, 'email': email, 'refreshToken': refreshToken}),
    );
    _controller.add(_current);
  }

  /// The refresh in flight, shared by every caller that arrives while it
  /// runs: startup fires several reads at once, and each would otherwise
  /// POST its own refresh (and race to store its own rotated token).
  Future<String?>? _refreshing;

  @override
  Future<String?> getIdToken() async {
    await _restoreSession();
    if (_current == null || _refreshToken == null) return null;
    if (_idToken != null && DateTime.now().isBefore(_expiry)) return _idToken;
    return _refreshing ??= _refresh().whenComplete(() => _refreshing = null);
  }

  /// Error codes that mean the saved session can never work again (as
  /// opposed to a transient outage).
  static const _deadSessionCodes = {
    'TOKEN_EXPIRED',
    'INVALID_REFRESH_TOKEN',
    'USER_DISABLED',
    'USER_NOT_FOUND',
    'CREDENTIAL_TOO_OLD_LOGIN_AGAIN',
  };

  Future<String?> _refresh() async {
    final refreshToken = _refreshToken;
    if (refreshToken == null) return null;
    final res = await _send(
      () => _http.post(
        Uri.parse('https://securetoken.googleapis.com/v1/token?key=$apiKey'),
        headers: {'Content-Type': 'application/x-www-form-urlencoded'},
        body: {'grant_type': 'refresh_token', 'refresh_token': refreshToken},
      ),
    );
    if (res.status != 200) {
      final code = ((res.body['error'] as Map?)?['message'] as String? ?? '')
          .split(' ')
          .first;
      if (_deadSessionCodes.contains(code)) {
        // Revoked or expired for good: end the session so the app returns to
        // the sign-in screen instead of looping on 401s.
        await signOut();
        return null;
      }
      throw const AuthException('Could not refresh your session. Retry.');
    }
    final idToken = res.body['id_token'];
    if (idToken is! String) {
      throw const AuthException('Could not refresh your session. Retry.');
    }
    _idToken = idToken;
    final rotated = res.body['refresh_token'];
    if (rotated is String && rotated != _refreshToken) {
      // Firebase may rotate the refresh token; losing the new one would
      // strand the next launch on an invalid one.
      _refreshToken = rotated;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _prefsKey,
        jsonEncode({
          'uid': _current?.uid,
          'email': _current?.email,
          'refreshToken': rotated,
        }),
      );
    }
    _expiry = DateTime.now().add(
      Duration(
        seconds: (int.tryParse('${res.body['expires_in']}') ?? 3600) - 60,
      ),
    );
    return _idToken;
  }

  @override
  Future<void> signOut() async {
    _current = null;
    _idToken = null;
    _refreshToken = null;
    _expiry = DateTime.fromMillisecondsSinceEpoch(0);
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefsKey);
    _controller.add(null);
  }

  static String _friendlyMessage(String rawCode) {
    // Some codes arrive as 'WEAK_PASSWORD : Password should be ...'.
    final code = rawCode.split(' ').first;
    return switch (code) {
      'EMAIL_EXISTS' => 'An account already exists for that email.',
      'EMAIL_NOT_FOUND' ||
      'INVALID_PASSWORD' ||
      'INVALID_LOGIN_CREDENTIALS' => 'Email or password is incorrect.',
      'INVALID_EMAIL' => 'That email address is not valid.',
      'WEAK_PASSWORD' => 'Password is too weak (use at least 6 characters).',
      'USER_DISABLED' => 'This account has been disabled.',
      'TOO_MANY_ATTEMPTS_TRY_LATER' => 'Too many attempts. Try again later.',
      _ => 'Authentication failed ($code).',
    };
  }
}
