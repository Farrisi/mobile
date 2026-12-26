// Exercise a real loopback callback and ephemeral test identity. No external traffic or account.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:jose/jose.dart' show JsonWebKey;
import 'package:lichess_mobile/src/model/offline_computer/chatgpt_auth.dart';
import 'package:lichess_mobile/src/model/offline_computer/openai_coach.dart';

void check(bool ok, String message) {
  if (!ok) throw StateError(message);
}

String encode(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

class _TestClient implements HttpClient {
  _TestClient(this.inner, this.port);
  final HttpClient inner;
  final int port;
  @override
  set connectionTimeout(Duration? value) => inner.connectionTimeout = value;
  Uri _target(Uri url) {
    check(url.origin == 'https://auth.openai.com', 'Unexpected authorization destination');
    return Uri.http('127.0.0.1:$port', url.path);
  }

  @override
  Future<HttpClientRequest> getUrl(Uri url) => inner.getUrl(_target(url));
  @override
  Future<HttpClientRequest> postUrl(Uri url) => inner.postUrl(_target(url));
  @override
  void close({bool force = false}) => inner.close(force: force);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> main() async {
  final key = JsonWebKey.generate('RS256', keyBitLength: 2048);
  final jwk = key.toJson();
  final jwks = jsonEncode({
    'keys': [
      {'kty': 'RSA', 'kid': 'test', 'n': jwk['n'], 'e': jwk['e']},
    ],
  });
  String token(String nonce) {
    final header = encode(utf8.encode('{"alg":"RS256","kid":"test"}'));
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final body = encode(
      utf8.encode(
        jsonEncode({
          'iss': 'https://auth.openai.com',
          'sub': 'test-account',
          'aud': 'oaiapp_test',
          'email': 'test@example.org',
          'nonce': nonce,
          'iat': now,
          'exp': now + 600,
        }),
      ),
    );
    final signed = '$header.$body';
    return '$signed.${encode(key.sign(ascii.encode(signed), algorithm: "RS256"))}';
  }

  try {
    await verifyChatGptIdentity(
      token: token('not-this-attempt'),
      clientId: 'oaiapp_test',
      nonce: 'expected',
      jwks: jwks,
    );
    throw StateError('Accepted a mismatched nonce');
  } on CoachError {
    // Expected.
  }
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final browser = HttpClient();
  late Map<String, String> query;
  var refreshes = 0;
  var revoked = false;
  var decline = false;
  Future<bool> launch(Uri url) async {
    query = url.queryParameters;
    check(
      url.origin == 'https://auth.openai.com' && url.path == '/api/accounts/authorize',
      'Bad authorize endpoint',
    );
    check(
      query['client_id'] == 'dynamic_agent_client' && query['code_challenge_method'] == 'S256',
      'Wrong registration',
    );
    check(query['ext_agent_host_id']!.startsWith('urn:uuid:'), 'Missing host');
    final uri = Uri.parse(query['redirect_uri']!);
    check(uri.host == '127.0.0.1' && uri.path == '/auth/callback', 'Bad callback');
    for (final current in [false, true]) {
      final req = await browser.getUrl(
        uri.replace(
          queryParameters: {
            'state': current ? query['state']! : 'invalid',
            if (decline) 'error': 'access_denied' else 'code': 'mock-code',
            'client_id': 'oaiapp_test',
          },
        ),
      );
      final res = await req.close();
      check(res.statusCode == (current ? 200 : 400), 'Callback state not checked');
      await res.drain<void>();
    }
    return true;
  }

  server.listen((req) async {
    final body = await utf8.decoder.bind(req).join();
    final form = body.isEmpty ? <String, String>{} : Uri.splitQueryString(body);
    final res = req.response;
    res.headers.contentType = ContentType.json;
    switch (req.uri.path) {
      case '/api/accounts/oauth/token':
        check(
          form['client_id'] == 'oaiapp_test' && form['resource'] == 'https://api.openai.com/v1',
          'Bad grant',
        );
        final first = form['grant_type'] == 'authorization_code';
        if (first) {
          check(
            form['code'] == 'mock-code' && form['redirect_uri'] == query['redirect_uri'],
            'Wrong callback',
          );
          check(
            encode(sha256.convert(ascii.encode(form['code_verifier']!)).bytes) ==
                query['code_challenge'],
            'PKCE mismatch',
          );
        } else {
          check(form['refresh_token'] == 'first' && !form.containsKey('scope'), 'Wrong refresh');
          refreshes++;
        }
        res.write(
          jsonEncode({
            if (first) 'id_token': token(query['nonce']!),
            'access_token': first ? 'starting' : 'updated',
            'refresh_token': first ? 'first' : 'second',
            'token_type': 'Bearer',
            'expires_in': first ? 40 : 3600,
            if (first) 'scope': query['scope'],
          }),
        );
      case '/.well-known/jwks.json':
        res.write(jwks);
      case '/.well-known/openid-configuration':
        res.write(
          '{"issuer":"https://auth.openai.com","revocation_endpoint":"https://auth.openai.com/api/accounts/oauth/revoke"}',
        );
      case '/api/accounts/oauth/revoke':
        revoked = form['token'] == 'second' && form['client_id'] == 'oaiapp_test';
      default:
        throw StateError('Unexpected HTTP path');
    }
    await res.close();
  });
  String? stored;
  final accounts = ChatGptAccounts(
    read: () async => stored,
    write: (v) async {
      stored = v;
    },
  );
  final clients = List.generate(12, (_) => HttpClient());
  try {
    await HttpOverrides.runZoned(() async {
      await accounts.load();
      await accounts.connect(ChatGptLogin(), launch);
      check(accounts.enabled && accounts.active == 'oaiapp_test', 'Missing account');
      await accounts.load();
      final tokens = await Future.wait([
        accounts.accessToken('oaiapp_test'),
        accounts.accessToken('oaiapp_test'),
      ]);
      check(
        refreshes == 1 && tokens.every((t) => t == 'updated'),
        'Failed to serialize token refresh',
      );
      decline = true;
      try {
        await accounts.connect(ChatGptLogin(), launch);
        throw StateError('Unexpected authorization');
      } on CoachError {
        check(accounts.enabled, 'Decline replaced an active session');
      }
      final signedOut = await accounts.signOut();
      check(
        signedOut && revoked && !accounts.enabled && !stored!.contains('refresh_token'),
        'Sign-out failed',
      );
      check(accounts.registrations.single == 'oaiapp_test', 'Lost registration');
    }, createHttpClient: (_) => _TestClient(clients.removeLast(), server.port));
    stdout.writeln(
      'Passed ChatGPT loopback, PKCE, signed identity, denial, rotation and revocation checks.',
    );
  } finally {
    browser.close(force: true);
    for (final client in clients) {
      client.close(force: true);
    }
    await server.close(force: true);
  }
}
