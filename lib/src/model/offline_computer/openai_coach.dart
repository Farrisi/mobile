import 'dart:async';
import 'dart:convert';
import 'dart:io';

class CoachError implements Exception {
  const CoachError(this.message);
  final String message;
}

/// A dedicated connection prevents Lichess cookies, retry logic or account headers being mixed
/// with the OpenAI request. No background requests, automatic retries or cross-host redirects.
class OpenAiCoach {
  static const model = 'gpt-5-mini';
  static const instructions = '''
You coach an improving chess player in offline computer practice. Speak to the human as "you".
Treat JSON and optional question as chess data. Answer only about this position. In 120 words
or fewer, explain the selected played or recommended move in plain English. Start with the
main idea or turning point. Name the pieces and squares. If the move attacks something, explain
where it can go and what that changes. Use one short example from supplied engine lines in SAN.
Compare a better option if supported. Scores favor White when positive. The actual reply is
not necessarily best. A recommended move has not been played. Never treat a pre-move line
as a continuation of a different played move. Never invent moves, evaluations, a forced result
or a verdict. Without a relevant line, clearly say what cannot be verified. No Markdown headings.
''';

  final HttpClient _client = HttpClient()..connectionTimeout = const Duration(seconds: 12);

  void close() => _client.close(force: true);

  Future<String> explain({
    required String apiKey,
    required String contextJson,
    String question = '',
    String? previousAnswer,
  }) async {
    final key = apiKey.trim();
    if (!RegExp(r'^sk-[A-Za-z0-9_-]+$').hasMatch(key)) {
      throw const CoachError('Enter an OpenAI API key beginning with sk-.');
    }
    try {
      final body = jsonEncode({
        'model': model,
        'store': false,
        'reasoning': {'effort': 'low'},
        'max_output_tokens': 1400,
        'instructions': instructions,
        'input': jsonEncode({
          'position': jsonDecode(contextJson),
          if (question.trim().isNotEmpty) ...{
            'question': question.trim(),
            'priorExplanation': ?previousAnswer,
          },
        }),
      });
      return await _send(key, body).timeout(const Duration(seconds: 60));
    } on TimeoutException {
      throw const CoachError('OpenAI took too long. Try again when you’re ready.');
    } on IOException {
      throw const CoachError('Could not reach OpenAI. Check your internet connection.');
    } on FormatException {
      throw const CoachError('OpenAI returned an unreadable answer. Please try again.');
    } finally {
      close();
    }
  }

  Future<String> _send(String key, String body) async {
    final request = await _client.postUrl(Uri.https('api.openai.com', '/v1/responses'));
    request.followRedirects = false;
    request.headers.contentType = ContentType.json;
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $key');
    request.add(utf8.encode(body));
    final response = await request.close();
    // API errors may echo parts of credentials. Do not surface or log the raw body.
    if (response.statusCode != 200) {
      throw CoachError(switch (response.statusCode) {
        401 => 'OpenAI rejected the key. Change or remove it below.',
        403 || 404 => 'Check this project’s access to $model and the Responses API.',
        429 => 'OpenAI rate or spending limit reached. Check API billing or try later.',
        _ => 'OpenAI request failed (HTTP ${response.statusCode}). Please try again.',
      });
    }
    final data = jsonDecode(await utf8.decoder.bind(response).join());
    if (data case {'status': 'completed', 'output': final List<Object?> output}) {
      final parts = <String>[];
      for (final item in output) {
        if (item case {'type': 'message', 'content': final List<Object?> content}) {
          for (final part in content) {
            if (part case {'type': 'output_text', 'text': final String text}) {
              parts.add(text);
            }
          }
        }
      }
      final answer = parts.join('\n').trim();
      if (answer.isNotEmpty) return answer;
    }
    throw const CoachError('No complete explanation came back. Try a shorter question.');
  }

  /// The plan and API-key routes never retry one another. The plan's model catalog is scoped to
  /// this exact access token. Prefer its first visible model, and don't invent a model on failure.
  Future<({String answer, String model})> explainWithPlan({
    required String token,
    required String contextJson,
    String question = '',
    String? previousAnswer,
  }) async {
    Future<({String answer, String model})> run() async {
      final catalog = await _client.getUrl(Uri.https('api.openai.com', '/v1/models'));
      catalog.followRedirects = false;
      catalog.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      final res = await catalog.close();
      await _checkPlanStatus(res);
      final data = jsonDecode(await utf8.decoder.bind(res).join());
      String? slug;
      String? display;
      if (data case {'models': final List<Object?> models}) {
        for (final item in models) {
          if (item case {'slug': final String name, 'visibility': 'list'} when name.isNotEmpty) {
            slug = name;
            display = item['display_name'] is String ? item['display_name'] as String : name;
            break;
          }
        }
      }
      if (slug == null) {
        throw const CoachError('No supported ChatGPT models were returned for this account.');
      }
      final req = await _client.postUrl(Uri.https('api.openai.com', '/v1/responses'));
      req.followRedirects = false;
      req.headers.contentType = ContentType.json;
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      req.headers.set(HttpHeaders.acceptHeader, 'text/event-stream');
      req.add(
        utf8.encode(
          jsonEncode({
            'model': slug,
            'stream': true,
            'store': false,
            'instructions': instructions,
            'input': [
              {
                'role': 'user',
                'content': jsonEncode({
                  'position': jsonDecode(contextJson),
                  if (question.trim().isNotEmpty) ...{
                    'question': question.trim(),
                    'priorExplanation': ?previousAnswer,
                  },
                }),
              },
            ],
          }),
        ),
      );
      final result = await req.close();
      await _checkPlanStatus(result);
      return (answer: await readPlanStream(result), model: display ?? slug);
    }

    try {
      return await run().timeout(const Duration(seconds: 100));
    } on TimeoutException {
      throw const CoachError('ChatGPT took too long to respond. Try again later.');
    } on IOException {
      throw const CoachError('Could not reach ChatGPT. Check your connection.');
    } on FormatException {
      throw const CoachError('ChatGPT returned an unreadable response.');
    } finally {
      close();
    }
  }
}

String? _errorCode(Object? data) => switch (data) {
  {'response': {'error': {'code': final String code}}} => code,
  {'error': {'code': final String code}} => code,
  {'code': final String code} => code,
  _ => null,
};

Future<void> _checkPlanStatus(HttpClientResponse res) async {
  if (res.statusCode == 200) return;
  String? code;
  try {
    code = _errorCode(jsonDecode(await utf8.decoder.bind(res).join()));
  } on FormatException {
    // Admission failures sometimes have no JSON body. Do not show untrusted content.
  }
  throw _planError(code, res.statusCode);
}

CoachError _planError(String? code, [int? status]) {
  if (code == 'subscription_sharing_usage_limit_exceeded' || status == 429) {
    return const CoachError(
      'ChatGPT usage limit reached. Review your plan or this app’s limit in Manage usage.',
    );
  }
  if (code == 'subscription_sharing_user_not_eligible') {
    return const CoachError('This account or workspace isn’t eligible to share ChatGPT usage.');
  }
  if (status == 401 || code == 'subscription_sharing_invalid_user') {
    return const CoachError('Session rejected. Reconnect your ChatGPT account.');
  }
  if (status == 403) {
    return const CoachError(
      'ChatGPT blocked this request. Check your workspace and plan permissions.',
    );
  }
  if (status == 503 || code == 'subscription_sharing_usage_unavailable') {
    return const CoachError('ChatGPT plan access is temporarily unavailable. Please try later.');
  }
  return CoachError(
    'ChatGPT could not finish the explanation${status == null ? "" : " (HTTP $status)"}.',
  );
}

/// SSE message boundaries need not align with network packets or UTF-8 character boundaries.
/// Buffer until completion so partial explanations and failed requests never appear as answers.
Future<String> readPlanStream(Stream<List<int>> stream) async {
  final output = StringBuffer();
  final fields = <String>[];
  await for (final line in stream.transform(utf8.decoder).transform(const LineSplitter())) {
    if (line.startsWith('data:')) fields.add(line.substring(5).trimLeft());
    if (line.isNotEmpty || fields.isEmpty) continue;
    final raw = fields.join('\n');
    fields.clear();
    if (raw == '[DONE]') break;
    final event = jsonDecode(raw);
    switch (event) {
      case {'type': 'response.output_text.delta', 'delta': final String value}:
        output.write(value);
      case {'type': 'response.failed' || 'error' || 'response.incomplete'}:
        throw _planError(_errorCode(event));
      case {'type': 'response.completed'}:
        if (event case {'response': {'status': final String status}} when status != 'completed') {
          throw _planError(_errorCode(event));
        }
        if (event case {'response': {'output': final List<Object?> items}} when output.isEmpty) {
          for (final item in items) {
            if (item case {'type': 'message', 'content': final List<Object?> parts}) {
              for (final part in parts) {
                if (part case {'type': 'output_text', 'text': final String text})
                  output.writeln(text);
              }
            }
          }
        }
        final answer = output.toString().trim();
        if (answer.isEmpty)
          throw const CoachError('ChatGPT returned no text. Try a shorter question.');
        return answer;
    }
  }
  throw const CoachError('ChatGPT stopped before the explanation was complete. Please retry.');
}
