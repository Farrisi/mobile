// Standalone contract test. All network traffic terminates at a loopback fake.
import 'dart:convert';
import 'dart:io';

import 'package:lichess_mobile/src/model/offline_computer/openai_coach.dart';

void check(bool ok, String message) {
  if (!ok) throw StateError(message);
}

class _LoopbackClient implements HttpClient {
  _LoopbackClient(this.inner, this.port);
  final HttpClient inner;
  final int port;

  @override
  set connectionTimeout(Duration? timeout) => inner.connectionTimeout = timeout;

  @override
  Future<HttpClientRequest> postUrl(Uri url) {
    check(url.toString() == 'https://api.openai.com/v1/responses', 'Wrong API destination');
    return inner.postUrl(Uri.parse('http://127.0.0.1:$port/mock'));
  }

  @override
  void close({bool force = false}) => inner.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> main() async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  var received = 0;
  final responses = [200, 401, 429, 307, 200, 200, 500];
  const key = 'sk-test_value';
  server.listen((request) async {
    final index = received++;
    check(request.method == 'POST' && request.uri.path == '/mock', 'Unexpected request');
    check(request.headers.value('authorization') == 'Bearer $key', 'Incorrect authorization');
    final body = await utf8.decoder.bind(request).join();
    check(!body.contains(key), 'Credential in body');
    final data = jsonDecode(body) as Map<String, dynamic>;
    check(data['store'] == false && data['model'] == OpenAiCoach.model, 'Incorrect API options');
    final input = jsonDecode(data['input'] as String) as Map<String, dynamic>;
    check(
      input['question'] == 'Why e4?' && input['priorExplanation'] == 'Prior',
      'Missing context',
    );
    check((input['position'] as Map<String, dynamic>)['moveUci'] == 'e5e4', 'Wrong move');
    final response = request.response..statusCode = responses[index];
    if (response.statusCode == 307) response.headers.set('Location', '/do-not-follow');
    response.headers.contentType = ContentType.json;
    response.write(switch (index) {
      0 => jsonEncode({
        'status': 'completed',
        'output': [
          {'type': 'reasoning'},
          {
            'type': 'message',
            'content': [
              {'type': 'output_text', 'text': 'Knight → g5'},
              {'type': 'output_text', 'text': 'Check f7.'},
            ],
          },
        ],
      }),
      4 => '{"status":"incomplete","output":[]}',
      5 => 'not-json',
      _ => 'Sensitive error text $key',
    });
    await response.close();
  });
  try {
    for (final status in responses) {
      final real = HttpClient();
      await HttpOverrides.runZoned(() async {
        final coach = OpenAiCoach();
        try {
          final result = await coach.explain(
            apiKey: key,
            contextJson: '{"moveUci":"e5e4"}',
            question: 'Why e4?',
            previousAnswer: 'Prior',
          );
          check(received == 1 && result == 'Knight → g5\nCheck f7.', 'Incorrect parsed result');
        } on CoachError catch (e) {
          check(received > 1 && !e.message.contains(key), 'Unexpected error or secret leak');
          if (status == 401) check(e.message.contains('rejected'), 'Wrong auth message');
          if (status == 429) check(e.message.contains('limit'), 'Wrong quota message');
          if (status == 307) check(e.message.contains('307'), 'Unexpected redirect');
        } finally {
          coach.close();
        }
      }, createHttpClient: (_) => _LoopbackClient(real, server.port));
    }
    check(received == responses.length, 'Unexpected request count');
    stdout.writeln('Passed $received local request/response checks.');
  } finally {
    await server.close(force: true);
  }
}
