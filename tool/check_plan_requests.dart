import 'dart:convert';
import 'dart:io';

import 'package:lichess_mobile/src/model/offline_computer/openai_coach.dart';

void check(bool ok, String why) {
  if (!ok) throw StateError(why);
}

class _Fake implements HttpClient {
  _Fake(this.inner, this.port);
  final HttpClient inner;
  final int port;
  @override
  set connectionTimeout(Duration? value) => inner.connectionTimeout = value;
  @override
  Future<HttpClientRequest> postUrl(Uri url) {
    check(url.toString() == 'https://api.openai.com/v1/responses', 'Unexpected destination');
    return inner.postUrl(Uri.http('127.0.0.1:$port', url.path));
  }

  @override
  Future<HttpClientRequest> getUrl(Uri url) {
    check(url.toString() == 'https://api.openai.com/v1/models', 'Unexpected model endpoint');
    return inner.getUrl(Uri.http('127.0.0.1:$port', url.path));
  }

  @override
  void close({bool force = false}) => inner.close(force: force);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> main() async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final real = HttpClient();
  var hits = 0;
  server.listen((req) async {
    hits++;
    check(req.headers.value('authorization') == 'Bearer token-for-test-only', 'Wrong credential');
    final res = req.response;
    if (req.method == 'GET') {
      res.headers.contentType = ContentType.json;
      res.write(
        '{"models":[{"slug":"skip","visibility":"hide"},{"slug":"allowed","visibility":"list","display_name":"Model A"}]}',
      );
    } else {
      final raw = await utf8.decoder.bind(req).join();
      final data = jsonDecode(raw) as Map<String, dynamic>;
      check(
        data['model'] == 'allowed' &&
            data['input'] is List &&
            data['stream'] == true &&
            data['store'] == false &&
            !data.containsKey('max_output_tokens') &&
            !raw.contains('token-for-test-only'),
        'Wrong plan payload',
      );
      res.headers.contentType = ContentType('text', 'event-stream', charset: 'utf-8');
      res.write(
        'event: response.output_text.delta\r\ndata: {"type":"response.output_text.delta","delta":"Nxe4 → d5"}\r\n\r\ndata: {"type":"response.completed"}\n\n',
      );
    }
    await res.close();
  });
  try {
    await HttpOverrides.runZoned(() async {
      final result = await OpenAiCoach().explainWithPlan(
        token: 'token-for-test-only',
        contextJson: '{"move":"Nxe4"}',
      );
      check(
        result.answer == 'Nxe4 → d5' && result.model == 'Model A' && hits == 2,
        'Incorrect plan answer',
      );
    }, createHttpClient: (_) => _Fake(real, server.port));
  } finally {
    await server.close(force: true);
  }
  for (final tail in [
    '',
    'data: [DONE]\n\n',
    'data: {"type":"response.failed","response":{"error":{"code":"subscription_sharing_usage_limit_exceeded"}}}\n\n',
    'data: {"type":"response.incomplete"}\n\n',
    'data: {"type":"error"}\n\n',
  ]) {
    try {
      final encoded = utf8.encode(
        'data: {"type":"response.output_text.delta","delta":"♞"}\n\n$tail',
      );
      await readPlanStream(Stream.fromIterable(encoded.map((b) => <int>[b])));
      throw StateError('Accepted a partial answer');
    } on CoachError catch (e) {
      if (tail.contains('usage_limit')) check(e.message.contains('limit'), 'Missing limit details');
    }
  }
  stdout.writeln('Passed ChatGPT catalog, request, completion, partial stream and limit checks.');
}
