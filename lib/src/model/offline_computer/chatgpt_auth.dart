import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:jose/jose.dart' show JsonWebKey;
import 'package:lichess_mobile/src/model/offline_computer/openai_coach.dart';

const _issuer = 'https://auth.openai.com';
const _resource = 'https://api.openai.com/v1';
const _direct = 'chatgpt.tokens.use.direct';
const _dynamic = 'dynamic_agent_client';
const _tokenPath = '/api/accounts/oauth/token';

String _url64(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');
final _random = Random.secure();
String _secret() => _url64(List.generate(32, (_) => _random.nextInt(256)));

String _newHost() {
  final b = List.generate(16, (_) => _random.nextInt(256));
  b[6] = (b[6] & 15) | 64;
  b[8] = (b[8] & 63) | 128;
  final hex = b.map((n) => n.toRadixString(16).padLeft(2, '0')).join();
  return 'urn:uuid:${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

typedef _Json = Map<String, dynamic>;

String _field(_Json data, String name) {
  final value = data[name];
  if (value is! String || value.isEmpty) throw const FormatException();
  return value;
}

/// Verify only with keys from the issuer. Never follow URLs or accept keys supplied in a token.
Future<({String subject, String? email})> verifyChatGptIdentity({
  required String token,
  required String clientId,
  required String nonce,
  required String jwks,
}) async {
  try {
    final parts = token.split('.');
    if (parts.length != 3) throw const FormatException();
    _Json decodePart(int i) =>
        jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(parts[i])))) as _Json;
    final header = decodePart(0);
    final kid = _field(header, 'kid');
    if (header['alg'] != 'RS256' || header.containsKey('crit') || header.containsKey('b64')) {
      throw const FormatException();
    }
    final keys = (jsonDecode(jwks) as _Json)['keys'] as List<dynamic>;
    final key = keys.whereType<_Json>().singleWhere(
      (k) =>
          k['kid'] == kid &&
          k['kty'] == 'RSA' &&
          (k['use'] == null || k['use'] == 'sig') &&
          (k['alg'] == null || k['alg'] == 'RS256'),
    );
    final verifier = JsonWebKey.fromJson({
      'kty': 'RSA',
      'n': _field(key, 'n'),
      'e': _field(key, 'e'),
      'alg': 'RS256',
    });
    if (!verifier.verify(
      ascii.encode('${parts[0]}.${parts[1]}'),
      base64Url.decode(base64Url.normalize(parts[2])),
      algorithm: 'RS256',
    )) {
      throw const FormatException();
    }
    final claims = decodePart(1);
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final aud = claims['aud'];
    final audienceOk =
        aud == clientId ||
        (aud is List<dynamic> &&
            aud.contains(clientId) &&
            (aud.length == 1 || claims['azp'] == clientId));
    if (claims['iss'] != _issuer ||
        !audienceOk ||
        (claims['azp'] != null && claims['azp'] != clientId) ||
        claims['nonce'] != nonce ||
        (claims['exp'] as num) <= now ||
        (claims['nbf'] != null && (claims['nbf'] as num) > now + 60) ||
        (claims['iat'] as num) > now + 60) {
      throw const FormatException();
    }
    return (subject: _field(claims, 'sub'), email: claims['email'] as String?);
  } catch (_) {
    throw const CoachError(
      'Could not verify your ChatGPT identity. Check the device clock and sign in again.',
    );
  }
}

/// One browser round trip. Bind first, use a random local port, and never echo callback data.
class ChatGptLogin {
  final _cancel = Completer<void>();
  HttpServer? _server;

  void cancel() {
    if (!_cancel.isCompleted) _cancel.complete();
    unawaited(_server?.close(force: true));
  }

  bool get cancelled => _cancel.isCompleted;

  Future<({String client, String code, String verifier, String redirect, String nonce})> authorize({
    required String host,
    required Future<bool> Function(Uri) openBrowser,
    String? clientId,
    String? idHint,
    bool askConsent = false,
  }) async {
    final server = _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final redirect = 'http://127.0.0.1:${server.port}/auth/callback';
    final state = _secret();
    final verifier = _secret();
    final nonce = _secret();
    final authorize = Uri.https('auth.openai.com', '/api/accounts/authorize', {
      'client_id': clientId ?? _dynamic,
      if (clientId == null) 'agent_name_hint': 'Practice Explain 2',
      if (clientId != null && idHint != null) 'id_token_hint': idHint,
      if (askConsent) 'prompt': 'consent',
      'ext_agent_host_id': host,
      'response_type': 'code',
      'redirect_uri': redirect,
      'scope': 'openid profile email offline_access resource.invoke $_direct',
      'resource': _resource,
      'state': state,
      'nonce': nonce,
      'code_challenge_method': 'S256',
      'code_challenge': _url64(sha256.convert(ascii.encode(verifier)).bytes),
    });
    final result = Completer<Map<String, String>?>();
    final sub = server.listen(
      (req) async {
        final res = req.response;
        try {
          final q = req.uri.queryParameters;
          final valid =
              !result.isCompleted &&
              req.method == 'GET' &&
              req.headers.host == '127.0.0.1' &&
              req.headers.port == server.port &&
              req.uri.path == '/auth/callback' &&
              q['state'] == state &&
              req.uri.queryParametersAll.values.every((v) => v.length == 1);
          res.headers.set('Cache-Control', 'no-store');
          res.headers.set('Referrer-Policy', 'no-referrer');
          res.headers.set('Content-Security-Policy', "default-src 'none'");
          res.headers.contentType = ContentType.html;
          if (!valid) {
            res.statusCode = HttpStatus.badRequest;
            res.write('Invalid or expired request.');
          } else {
            res.write(
              '<!doctype html><meta name="viewport" content="width=device-width,initial-scale=1"><title>Practice Explain 2</title><h2>Return to Practice Explain 2</h2><p>Close this tab and switch back to the app to see your sign-in status.</p>',
            );
            await res.close();
            if (!result.isCompleted) result.complete(q);
            return;
          }
          await res.close();
        } catch (_) {
          // Closing the browser or the sheet can interrupt the loopback response.
        }
      },
      onError: (Object _) {
        if (!result.isCompleted) result.complete(null);
      },
    );
    try {
      if (cancelled || !await openBrowser(authorize)) {
        throw const CoachError('Could not open sign-in. Check your default browser.');
      }
      final q = await Future.any([
        result.future,
        _cancel.future.then<Map<String, String>?>((_) => null),
      ]).timeout(const Duration(minutes: 5));
      if (q == null || q.containsKey('error')) {
        throw const CoachError('ChatGPT sign-in was canceled or declined.');
      }
      final client = q['client_id'] ?? clientId;
      final code = q['code'];
      if (client == null ||
          client.isEmpty ||
          client == _dynamic ||
          code == null ||
          code.isEmpty ||
          (clientId != null && clientId != client) ||
          (q['iss'] != null && q['iss'] != _issuer)) {
        throw const CoachError('The browser returned an incomplete or mismatched sign-in.');
      }
      return (client: client, code: code, verifier: verifier, redirect: redirect, nonce: nonce);
    } finally {
      await sub.cancel();
      await server.close(force: true);
      _server = null;
    }
  }
}

class _GrantError implements Exception {
  const _GrantError(this.code);
  final String? code;
}

/// These operations have no Lichess headers or request logging and cannot follow redirects.
Future<_Json> _auth(String path, {Map<String, String>? form}) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 12);
  Future<_Json> execute() async {
    final uri = Uri.https('auth.openai.com', path);
    final req = form == null ? await client.getUrl(uri) : await client.postUrl(uri);
    req.followRedirects = false;
    if (form != null) {
      req.headers.contentType = ContentType(
        'application',
        'x-www-form-urlencoded',
        charset: 'utf-8',
      );
      req.add(utf8.encode(Uri(queryParameters: form).query));
    }
    final res = await req.close();
    final raw = await utf8.decoder.bind(res).join();
    if (res.statusCode != 200) {
      String? error;
      try {
        final value = (jsonDecode(raw) as _Json)['error'];
        error = value is String ? value : (value as _Json)['code'] as String?;
      } catch (_) {}
      throw _GrantError(error);
    }
    return raw.isEmpty ? <String, dynamic>{} : jsonDecode(raw) as _Json;
  }

  try {
    return await execute().timeout(const Duration(seconds: 25));
  } finally {
    client.close(force: true);
  }
}

/// One secure-storage item is replaced atomically, including rotated refresh tokens. The UI
/// shares this object between sheets. Serialize mutations even when an earlier sheet is gone.
class ChatGptAccounts {
  ChatGptAccounts({required this.read, required this.write});
  final Future<String?> Function() read;
  final Future<void> Function(String) write;
  Future<void> _tail = Future.value();
  _Json _data = {};
  Future<T> _serial<T>(Future<T> Function() action) {
    final task = _tail.then((_) => action());
    _tail = task.then<void>((_) {}, onError: (Object _) {});
    return task;
  }

  Future<void> load() => _serial(() async {
    final raw = await read();
    if (raw == null) {
      await _save({'host': _newHost(), 'accounts': <String, dynamic>{}});
    } else {
      _data = jsonDecode(raw) as _Json;
    }
  });

  Future<void> _save(_Json data) async {
    await write(jsonEncode(data));
    _data = data;
  }

  _Json get _accounts => _data['accounts'] as _Json? ?? {};
  String? get active => _data['active'] as String?;
  Iterable<String> get registrations => _accounts.keys;
  String label(String id) {
    final email = (_accounts[id] as _Json)['email'] as String? ?? 'ChatGPT';
    return '$email · ${id.substring(max(0, id.length - 6))}';
  }

  bool get enabled => active != null && _hasGrant(_accounts[active] as _Json);
  bool get showWelcome => enabled && _data['welcomed'] != true;
  Future<void> dismissWelcome() => _serial(() => _save({..._data, 'welcomed': true}));
  bool _hasGrant(_Json account) =>
      ((account['scope'] as String?) ?? '').split(' ').contains(_direct);

  Future<void> _put(String id, _Json entry, {required bool select}) => _save({
    ..._data,
    'accounts': {..._accounts, id: entry},
    if (select) 'active': id,
  });

  _Json _tokens(_Json response, _Json previous) {
    final expiry = response['expires_in'] as int;
    if (expiry <= 0 || (response['token_type'] as String).toLowerCase() != 'bearer') {
      throw const CoachError('Unexpected ChatGPT token response. Please reconnect.');
    }
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    return {
      ...previous,
      'scope': response['scope'] as String? ?? previous['scope'] ?? '',
      'access_token': _field(response, 'access_token'),
      'refresh_token': _field(response, 'refresh_token'),
      'expires': now + expiry,
      'earliest': response['earliest_refresh_at'] ?? 0,
    };
  }

  Future<void> connect(ChatGptLogin login, Future<bool> Function(Uri) openBrowser, {String? id}) =>
      _serial(() async {
        final prior = id == null ? null : _accounts[id] as _Json;
        final attempt = await login.authorize(
          host: _field(_data, 'host'),
          openBrowser: openBrowser,
          clientId: id,
          idHint: prior?['id_token'] as String?,
          askConsent: prior?['access_token'] != null && !_hasGrant(prior!),
        );
        if (login.cancelled) return;
        final client = attempt.client;
        final _Json response;
        try {
          response = await _auth(
            _tokenPath,
            form: {
              'grant_type': 'authorization_code',
              'client_id': client,
              'code': attempt.code,
              'code_verifier': attempt.verifier,
              'redirect_uri': attempt.redirect,
              'resource': _resource,
            },
          );
        } on _GrantError {
          throw const CoachError('OpenAI could not complete sign-in. Please start a new sign-in.');
        }
        final token = _field(response, 'id_token');
        final identity = await verifyChatGptIdentity(
          token: token,
          clientId: client,
          nonce: attempt.nonce,
          jwks: jsonEncode(await _auth('/.well-known/jwks.json')),
        );
        final known = _accounts[client] as _Json?;
        if (known != null && known['sub'] != identity.subject) {
          throw const CoachError(
            'ChatGPT returned a different account. Your saved account was kept.',
          );
        }
        if (login.cancelled) return;
        final entry = _tokens(response, {
          'sub': identity.subject,
          'email': identity.email,
          'id_token': token,
        });
        await _put(client, entry, select: true);
      });

  Future<void> _clear(String id, _Json entry) => _save({
    ..._data,
    if (id == active) 'active': null,
    'accounts': {
      ..._accounts,
      id: {'sub': entry['sub'], 'email': entry['email']},
    },
  });

  Future<bool> signOut() => _serial(() async {
    final id = active;
    if (id == null) return true;
    final entry = _accounts[id] as _Json;
    var revoked = false;
    for (var i = 0; i < 2 && !revoked; i++) {
      if (i > 0) await Future<void>.delayed(const Duration(milliseconds: 600));
      try {
        final config = await _auth('/.well-known/openid-configuration');
        final endpoint = Uri.parse(_field(config, 'revocation_endpoint'));
        if (config['issuer'] != _issuer ||
            endpoint.origin != _issuer ||
            endpoint.path != '/api/accounts/oauth/revoke')
          break;
        await _auth(
          endpoint.path,
          form: {
            'token': _field(entry, 'refresh_token'),
            'client_id': id,
            'token_type_hint': 'refresh_token',
          },
        );
        revoked = true;
      } catch (_) {
        // Local sign-out must work offline too.
      }
    }
    await _clear(id, entry);
    return revoked;
  });

  Future<String> accessToken(String id) => _serial(() async {
    if (active != id || !enabled) {
      throw const CoachError('Authorize ChatGPT plan usage before sending a question.');
    }
    final entry = _accounts[id] as _Json;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final earliest = entry['earliest'];
    if (now + 90 < (entry['expires'] as int) ||
        (earliest is int && now < earliest && now < (entry['expires'] as int))) {
      return _field(entry, 'access_token');
    }
    try {
      final updated = _tokens(
        await _auth(
          _tokenPath,
          form: {
            'grant_type': 'refresh_token',
            'client_id': id,
            'refresh_token': _field(entry, 'refresh_token'),
            'resource': _resource,
          },
        ),
        entry,
      );
      await _put(id, updated, select: true);
      if (!_hasGrant(updated)) throw const CoachError('Enable ChatGPT plan usage to continue.');
      return _field(updated, 'access_token');
    } on _GrantError catch (e) {
      if (const {
        'invalid_grant',
        'invalid_refresh_token',
        'token_expired',
        'refresh_token_expired',
        'refresh_token_invalidated',
        'refresh_token_reused',
      }.contains(e.code)) {
        await _clear(id, entry);
        throw const CoachError('Your ChatGPT session ended. Sign in with the saved account again.');
      }
      throw const CoachError('Unable to renew your ChatGPT session. Try again later.');
    }
  });
}
