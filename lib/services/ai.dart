/// AI provider abstraction + the two free providers: Google Gemini (free
/// tier API key) and Ollama (local models on the user's own PC).
/// Other providers (OpenAI, Anthropic, ...) can implement [LlmProvider].
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'net.dart';

class LlmResponse {
  final String text;
  final int inputTokens;
  final int outputTokens;
  final List<String> sourceUrls; // grounding sources, if any
  const LlmResponse(this.text, {this.inputTokens = 0, this.outputTokens = 0, this.sourceUrls = const []});
}

/// A failure with a message written for the user.
class LlmError implements Exception {
  final String message;
  final bool retryable;
  LlmError(this.message, {this.retryable = false});
  @override
  String toString() => message;
}

abstract class LlmProvider {
  String get name;

  /// True when the provider can search the web itself (Gemini grounding).
  bool get canSearchWeb;

  /// Rough context budget in characters for one prompt.
  int get contextChars;

  Future<LlmResponse> complete({
    required String system,
    required String user,
    required CancelToken cancel,
    bool webSearch = false,
    bool jsonOnly = true,
    int maxOutputTokens = 8192,
  });

  /// Tiny request used by "Test connection".
  Future<String> test(CancelToken cancel);
}

bool isRetryableLlm(Object e) => e is LlmError && e.retryable;

class GeminiProvider implements LlmProvider {
  final String apiKey;
  final String model;
  final bool allowSearch;
  GeminiProvider(this.apiKey, this.model, {this.allowSearch = true});

  @override
  String get name => 'Gemini ($model)';
  @override
  bool get canSearchWeb => allowSearch;
  @override
  int get contextChars => 400000;

  Uri _uri(String path) => Uri.parse('https://generativelanguage.googleapis.com/v1beta/$path');

  @override
  Future<LlmResponse> complete({
    required String system,
    required String user,
    required CancelToken cancel,
    bool webSearch = false,
    bool jsonOnly = true,
    int maxOutputTokens = 8192,
  }) async {
    if (apiKey.isEmpty) throw LlmError('No Gemini API key yet. Add a free key in Settings > AI engine.');
    cancel.check();
    final useSearch = webSearch && allowSearch;
    final body = <String, dynamic>{
      'systemInstruction': {
        'parts': [
          {'text': system}
        ]
      },
      'contents': [
        {
          'role': 'user',
          'parts': [
            {'text': user}
          ]
        }
      ],
      'generationConfig': {
        'temperature': 0.2,
        'maxOutputTokens': maxOutputTokens,
        // JSON mode cannot be combined with the search tool.
        if (jsonOnly && !useSearch) 'responseMimeType': 'application/json',
      },
      if (useSearch)
        'tools': [
          {'google_search': <String, dynamic>{}}
        ],
    };
    final client = cancel.newClient();
    http.Response res;
    try {
      res = await client
          .post(_uri('models/${Uri.encodeComponent(model)}:generateContent'),
              headers: {'x-goog-api-key': apiKey, 'Content-Type': 'application/json'},
              body: jsonEncode(body))
          .timeout(const Duration(seconds: 180));
    } catch (e) {
      if (cancel.isCancelled) throw CancelledException();
      throw LlmError('Gemini: ${describeNetError(e)}', retryable: e is TimeoutException);
    }
    final text = utf8.decode(res.bodyBytes);
    if (res.statusCode != 200) throw _error(res.statusCode, text, useSearch);
    final j = jsonDecode(text) as Map<String, dynamic>;
    final cands = (j['candidates'] as List?) ?? const [];
    if (cands.isEmpty) {
      final block = (j['promptFeedback'] as Map?)?['blockReason'];
      throw LlmError('Gemini returned no answer${block != null ? ' (blocked: $block)' : ''}.');
    }
    final c0 = cands.first as Map;
    final parts = ((c0['content'] as Map?)?['parts'] as List?) ?? const [];
    final out = parts.whereType<Map>().map((p) => p['text'] ?? '').join();
    final finish = '${c0['finishReason'] ?? ''}';
    if (out.trim().isEmpty) {
      throw LlmError('Gemini returned an empty answer (finish reason: $finish).', retryable: finish != 'SAFETY');
    }
    final usage = (j['usageMetadata'] as Map?) ?? const {};
    final urls = <String>[];
    final gm = c0['groundingMetadata'] as Map?;
    for (final ch in (gm?['groundingChunks'] as List?) ?? const []) {
      final uri = ((ch as Map)['web'] as Map?)?['uri'];
      if (uri is String) urls.add(uri);
    }
    return LlmResponse(out,
        inputTokens: (usage['promptTokenCount'] as num?)?.toInt() ?? 0,
        outputTokens: ((usage['candidatesTokenCount'] as num?)?.toInt() ?? 0) +
            ((usage['thoughtsTokenCount'] as num?)?.toInt() ?? 0),
        sourceUrls: urls);
  }

  LlmError _error(int status, String body, bool usedSearch) {
    var msg = '';
    try {
      msg = '${((jsonDecode(body) as Map)['error'] as Map)['message']}';
    } catch (_) {}
    final lower = msg.toLowerCase();
    if (status == 400 && (lower.contains('api key') || lower.contains('api_key'))) {
      return LlmError('Gemini rejected the API key. Check it in Settings > AI engine.');
    }
    if (status == 403) return LlmError('Gemini: permission denied for this key or model ($msg).');
    if (status == 404) return LlmError('Gemini: model "$model" not found. Pick another model in Settings.');
    if (status == 429) {
      if (usedSearch) {
        return LlmError(
            'Gemini free quota reached (Google Search grounding is very limited on the free tier). '
            'Try again later, or turn off "Gemini searches the web" so the app searches and Gemini only reads.',
            retryable: true);
      }
      return LlmError('Gemini free quota / rate limit reached. Wait a minute and try again.', retryable: true);
    }
    if (status >= 500) return LlmError('Gemini is temporarily unavailable ($status).', retryable: true);
    return LlmError('Gemini error $status: $msg');
  }

  @override
  Future<String> test(CancelToken cancel) async {
    final r = await complete(
        system: 'Reply with JSON only.', user: 'Return {"ok": true}', cancel: cancel, maxOutputTokens: 50);
    return 'Gemini answered: ${r.text.trim()}';
  }

  /// Lists model ids usable with generateContent.
  Future<List<String>> listModels(CancelToken cancel) async {
    final client = cancel.newClient();
    final res = await client
        .get(_uri('models?pageSize=200'), headers: {'x-goog-api-key': apiKey})
        .timeout(const Duration(seconds: 30));
    if (res.statusCode != 200) throw _error(res.statusCode, res.body, false);
    final j = jsonDecode(utf8.decode(res.bodyBytes)) as Map;
    return ((j['models'] as List?) ?? const [])
        .whereType<Map>()
        .where((m) => ((m['supportedGenerationMethods'] as List?) ?? const []).contains('generateContent'))
        .map((m) => '${m['name']}'.replaceFirst('models/', ''))
        .toList();
  }
}

class OllamaProvider implements LlmProvider {
  final String baseUrl;
  final String model;
  OllamaProvider(this.baseUrl, this.model);

  String get _base => baseUrl.trim().replaceFirst(RegExp(r'/+$'), '');

  @override
  String get name => 'Ollama ($model)';
  @override
  bool get canSearchWeb => false;
  @override
  int get contextChars => 40000;

  @override
  Future<LlmResponse> complete({
    required String system,
    required String user,
    required CancelToken cancel,
    bool webSearch = false,
    bool jsonOnly = true,
    int maxOutputTokens = 8192,
  }) async {
    cancel.check();
    final client = cancel.newClient();
    http.Response res;
    try {
      res = await client
          .post(Uri.parse('$_base/api/chat'),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({
                'model': model,
                'stream': false,
                if (jsonOnly) 'format': 'json',
                'options': {'temperature': 0.2, 'num_ctx': 16384, 'num_predict': maxOutputTokens},
                'messages': [
                  {'role': 'system', 'content': system},
                  {'role': 'user', 'content': user},
                ],
              }))
          .timeout(const Duration(minutes: 10));
    } catch (e) {
      if (cancel.isCancelled) throw CancelledException();
      throw LlmError(
          'Could not reach Ollama at $_base. Is Ollama running on your PC, and is the address right? '
          'From a phone, use the PC\'s Wi-Fi address (e.g. http://192.168.1.20:11434) and start Ollama with OLLAMA_HOST=0.0.0.0. '
          '(${describeNetError(e)})',
          retryable: e is TimeoutException);
    }
    final text = utf8.decode(res.bodyBytes);
    if (res.statusCode == 404) {
      throw LlmError('Ollama: model "$model" is not installed. Run: ollama pull $model');
    }
    if (res.statusCode != 200) {
      throw LlmError('Ollama error ${res.statusCode}: ${text.length > 300 ? text.substring(0, 300) : text}',
          retryable: res.statusCode >= 500);
    }
    final j = jsonDecode(text) as Map;
    var content = '${(j['message'] as Map?)?['content'] ?? ''}';
    // Thinking models may wrap reasoning in <think> tags.
    content = content.replaceAll(RegExp(r'<think>[\s\S]*?</think>'), '').trim();
    return LlmResponse(content,
        inputTokens: (j['prompt_eval_count'] as num?)?.toInt() ?? 0,
        outputTokens: (j['eval_count'] as num?)?.toInt() ?? 0);
  }

  @override
  Future<String> test(CancelToken cancel) async {
    final models = await listModels(cancel);
    if (!models.contains(model) && !models.any((m) => m.startsWith('$model:'))) {
      return 'Connected. Model "$model" is not installed yet. Installed: ${models.isEmpty ? 'none' : models.join(', ')}. Run: ollama pull $model';
    }
    final r = await complete(
        system: 'Reply with JSON only.', user: 'Return {"ok": true}', cancel: cancel, maxOutputTokens: 30);
    return 'Ollama answered: ${r.text.trim()}';
  }

  Future<List<String>> listModels(CancelToken cancel) async {
    final client = cancel.newClient();
    http.Response res;
    try {
      res = await client.get(Uri.parse('$_base/api/tags')).timeout(const Duration(seconds: 10));
    } catch (e) {
      throw LlmError('Could not reach Ollama at $_base (${describeNetError(e)}).');
    }
    if (res.statusCode != 200) throw LlmError('Ollama returned ${res.statusCode}.');
    final j = jsonDecode(utf8.decode(res.bodyBytes)) as Map;
    return ((j['models'] as List?) ?? const []).whereType<Map>().map((m) => '${m['name']}').toList();
  }
}
