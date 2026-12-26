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
}
