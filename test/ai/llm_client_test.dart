import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:exam_corrector/ai/ai_settings.dart';
import 'package:exam_corrector/ai/llm_client.dart';
import 'package:exam_corrector/ai/model_request.dart';
import 'package:exam_corrector/ai/model_roles.dart';
import 'package:exam_corrector/ai/providers.dart';
import 'package:exam_corrector/ai/usage.dart';
import 'package:exam_corrector/core/errors/app_exception.dart';

const String _marker = 'groq/openai/gpt-oss-120b';
const String _checker = 'groq/qwen/qwen3.8-27b';

const Map<String, String> _keys = <String, String>{Providers.groqKeyName: 'gsk-key'};

AiSettings _settings({Map<String, String> values = _keys, int retries = 0}) =>
    AiSettings.fromMap(values, fallback: <String, String>{AiSettings.retriesName: '$retries'});

/// [settings] with Groq's time limits shortened, for timeouts a test can wait
/// out.
AiSettings _fast(AiSettings settings, {Duration? header, Duration? total}) {
  final ModelProvider p = settings.providers.byId(Providers.groq)!;
  return settings.copyWith(
    providers: Providers(<String, ModelProvider>{
      Providers.groq: ModelProvider(
        id: p.id,
        label: p.label,
        baseUrl: p.baseUrl,
        apiKey: p.apiKey,
        keyName: p.keyName,
        jsonSchema: p.jsonSchema,
        sendsEffort: p.sendsEffort,
        dailyAllowance: p.dailyAllowance,
        maxAnswerTokens: p.maxAnswerTokens,
        headerTimeout: header ?? p.headerTimeout,
        idleTimeout: p.idleTimeout,
        totalTimeout: total ?? p.totalTimeout,
      ),
    }),
  );
}

const Map<String, Object?> _schema = <String, Object?>{
  'type': 'object',
  'properties': <String, Object?>{
    'marks': <String, Object?>{'type': 'number'},
  },
  'required': <String>['marks'],
};

ModelRequest _request({int maxTokens = 4000}) => ModelRequest(
      purpose: 'marking',
      systemInstruction: 'You mark exams.',
      parts: const <ContentPart>[TextPart('Question 11 (2 marks)')],
      schema: _schema,
      maxTokens: maxTokens,
      truncationHint: 'Too long.',
    );

/// An OpenAI-style event stream: [text] in two content deltas, after a
/// reasoning delta the client must ignore.
Stream<List<int>> _sse(String text, {String finish = 'stop'}) {
  Map<String, Object?> chunk(Map<String, Object?> delta, [String? reason]) => <String, Object?>{
        'choices': <Object?>[
          <String, Object?>{'index': 0, 'delta': delta, 'finish_reason': reason},
        ],
      };
  final List<Map<String, Object?>> events = <Map<String, Object?>>[
    chunk(<String, Object?>{'reasoning': 'thinking about it'}),
    chunk(<String, Object?>{'content': text.substring(0, text.length ~/ 2)}),
    chunk(<String, Object?>{'content': text.substring(text.length ~/ 2)}),
    chunk(<String, Object?>{}, finish),
  ];
  final String body = events.map((Map<String, Object?> e) => 'data: ${jsonEncode(e)}\n\n').join();
  return Stream<List<int>>.value(utf8.encode('${body}data: [DONE]\n\n'));
}

http.StreamedResponse _ok(String text, {String finish = 'stop'}) =>
    http.StreamedResponse(_sse(text, finish: finish), 200);

http.StreamedResponse _status(int status, String body, {Map<String, String> headers = const <String, String>{}}) =>
    http.StreamedResponse(Stream<List<int>>.value(utf8.encode(body)), status, headers: headers);

/// Groq's 429, as it words a per-minute or a daily limit.
String _groqLimit({required bool daily}) => jsonEncode(<String, Object?>{
      'error': <String, Object?>{
        'message': daily
            ? 'Rate limit reached for model `openai/gpt-oss-120b` in organization `org_x` service tier `on_demand` '
                'on tokens per day (TPD): Limit 200000, Used 199500, Requested 1800. Please try again in 7m12.5s.'
            : 'Rate limit reached for model `openai/gpt-oss-120b` in organization `org_x` service tier `on_demand` '
                'on tokens per minute (TPM): Limit 8000, Used 7200, Requested 1500. Please try again in 3.75s.',
        'type': 'tokens',
        'code': 'rate_limit_exceeded',
      },
    });

LlmClient _client(
  Future<http.StreamedResponse> Function(http.BaseRequest request, Map<String, dynamic> body) handler, {
  AiSettings? settings,
  UsageMonitor? usage,
}) {
  final AiSettings resolved = settings ?? _settings();
  return LlmClient(
    () => resolved,
    retryDelays: const <Duration>[],
    maxRetryWait: Duration.zero,
    usage: usage,
    client: MockClient.streaming((http.BaseRequest request, http.ByteStream body) async {
      final String text = await body.bytesToString();
      return handler(request, text.isEmpty ? <String, dynamic>{} : jsonDecode(text) as Map<String, dynamic>);
    }),
  );
}

void main() {
  group('the request', () {
    test('one chat-completions request to Groq: a JSON object, no effort, the schema in the instruction', () async {
      late http.BaseRequest raw;
      late Map<String, dynamic> sent;
      final LlmClient client = _client((http.BaseRequest request, Map<String, dynamic> body) async {
        raw = request;
        sent = body;
        return _ok('{"marks": 2}');
      });

      final ModelResponse response = await client.requestJson(_request(), models: <String>[_marker]);

      expect(response.payload, <String, Object?>{'marks': 2});
      expect(response.model, _marker);
      expect(raw.url.toString(), '${Providers.defaultGroqUrl}/chat/completions');
      expect(raw.headers['authorization'], 'Bearer gsk-key');
      expect(sent['model'], 'openai/gpt-oss-120b', reason: 'the model keeps its own slash');
      expect(sent['temperature'], 0);
      expect(sent['response_format'], <String, Object?>{'type': 'json_object'});
      expect(sent.containsKey('reasoning_effort'), isFalse);
      final List<dynamic> messages = sent['messages'] as List<dynamic>;
      expect((messages.first as Map<String, dynamic>)['content'], contains('"required":["marks"]'));
      final List<dynamic> content = (messages.last as Map<String, dynamic>)['content'] as List<dynamic>;
      expect(content.single, <String, Object?>{'type': 'text', 'text': 'Question 11 (2 marks)'});
    });

    test('a model name splits at its first slash only', () {
      expect(parseModelName(_marker), (provider: 'groq', model: 'openai/gpt-oss-120b'));
      expect(parseModelName('gpt-oss-120b'), isNull);
      expect(parseModelName('groq/'), isNull);
    });

    test('answers are sized to what Groq allows, and a cap wins', () {
      final ModelProvider groq = _settings().providers.byId(Providers.groq)!;
      expect(LlmClient.requestBody(groq, _marker, _request(maxTokens: 32000))['max_tokens'], 8192);
      final ModelRequest capped = ModelRequest(
        purpose: 'reading',
        systemInstruction: '',
        parts: const <ContentPart>[TextPart('x')],
        schema: _schema,
        maxTokens: 4000,
        answerCap: 500,
        enforceSchema: false,
      );
      final Map<String, Object?> body = LlmClient.requestBody(groq, _marker, capped);
      expect(body['max_tokens'], 500);
      expect(body.containsKey('response_format'), isFalse);
      expect(body['messages'] as List<dynamic>, hasLength(1));
    });
  });

  group('reading the answer', () {
    test('thinking, a code fence, or a word before the JSON are all read', () {
      expect(LlmClient.decodeJson('<think>hmm</think>\n```json\n{"marks": 1}\n```'), <String, Object?>{'marks': 1});
      expect(LlmClient.decodeJson('Here is the result: {"marks": 3} — done.'), <String, Object?>{'marks': 3});
      expect(LlmClient.decodeJson('```json\n[{"a": 1}]\n```'), <Object?>[<String, Object?>{'a': 1}]);
      expect(() => LlmClient.decodeJson('no json here'), throwsFormatException);
    });

    test('asks once more when the answer is not JSON', () async {
      int calls = 0;
      final LlmClient client = _client((http.BaseRequest request, Map<String, dynamic> body) async {
        calls++;
        return _ok(calls == 1 ? 'The student gets two marks.' : '{"marks": 2}');
      });

      final ModelResponse response = await client.requestJson(_request(), models: <String>[_marker]);

      expect(calls, 2);
      expect(response.payload, <String, Object?>{'marks': 2});
    });

    test('an answer cut off at the output limit is reported as truncated', () async {
      final LlmClient client =
          _client((http.BaseRequest request, Map<String, dynamic> body) async => _ok('{"marks"', finish: 'length'));

      await expectLater(
        client.requestJson(_request(), models: <String>[_marker]),
        throwsA(isA<CorrectionException>().having((CorrectionException e) => e.truncated, 'truncated', isTrue)),
      );
    });
  });

  group('moving down the list', () {
    test('without the key, it says which key to add', () async {
      final LlmClient client = _client(
        (http.BaseRequest request, Map<String, dynamic> body) async => _ok('{"marks": 1}'),
        settings: _settings(values: const <String, String>{}),
      );
      await expectLater(
        client.requestJson(_request(), models: <String>[_marker]),
        throwsA(isA<CorrectionException>()
            .having((CorrectionException e) => e.message, 'message', contains(Providers.groqKeyName))),
      );
    });

    test('a model that never starts answering is left for the next', () async {
      final LlmClient client = _client((http.BaseRequest request, Map<String, dynamic> body) async {
        if (body['model'] == 'openai/gpt-oss-120b') return Completer<http.StreamedResponse>().future;
        return _ok('{"marks": 4}');
      }, settings: _fast(_settings(), header: const Duration(milliseconds: 50)));

      final ModelResponse response = await client.requestJson(_request(), models: <String>[_marker, _checker]);

      expect(response.model, _checker);
    });

    test('an answer that stalls mid-way is left once its time is up', () async {
      final LlmClient client = _client((http.BaseRequest request, Map<String, dynamic> body) async {
        if (body['model'] == 'openai/gpt-oss-120b') {
          // Starts answering, then keeps the connection open without a word.
          final StreamController<List<int>> stalled = StreamController<List<int>>();
          stalled.add(utf8.encode('data: {"choices":[{"delta":{"reasoning":"…"}}]}\n\n'));
          addTearDown(stalled.close);
          return http.StreamedResponse(stalled.stream, 200);
        }
        return _ok('{"marks": 5}');
      }, settings: _fast(_settings(), total: const Duration(milliseconds: 80)));

      final List<String> progress = <String>[];
      final ModelResponse response = await client.requestJson(
        _request(),
        models: <String>[_marker, _checker],
        onProgress: progress.add,
      );

      expect(response.model, _checker);
      expect(progress.single, contains('took longer than'));
    });
  });

  group("Groq's allowances", () {
    test('a per-minute token limit waits and retries the same model', () async {
      int calls = 0;
      final UsageMonitor usage = UsageMonitor();
      final LlmClient client = _client((http.BaseRequest request, Map<String, dynamic> body) async {
        calls++;
        if (calls <= 3) return _status(429, _groqLimit(daily: false));
        return _ok('{"marks": 2}');
      }, settings: _settings(retries: 1), usage: usage);

      final ModelResponse response = await client.requestJson(_request(), models: <String>[_marker]);

      expect(calls, 4, reason: 'waited out more often than an error is retried');
      expect(response.model, _marker);
      expect(usage.isExhausted(_marker), isFalse, reason: 'a minute is not a day');
    });

    test('a daily limit moves to the next model and is remembered', () async {
      final DateTime now = DateTime.utc(2026, 12, 4, 10);
      final UsageMonitor usage = UsageMonitor(clock: () => now, dailyAllowance: (String m) => m.startsWith('groq/'));
      final List<String> asked = <String>[];
      final LlmClient client = _client((http.BaseRequest request, Map<String, dynamic> body) async {
        asked.add(body['model'] as String);
        if (body['model'] == 'openai/gpt-oss-120b') return _status(429, _groqLimit(daily: true));
        return _ok('{"marks": 1}');
      }, usage: usage, settings: _settings(retries: 2));

      final ModelResponse response = await client.requestJson(_request(), models: <String>[_marker, _checker]);

      expect(response.model, _checker);
      expect(asked, <String>['openai/gpt-oss-120b', 'qwen/qwen3.8-27b']);
      expect(usage.isExhausted(_marker), isTrue);
    });

    test('a daily allowance that comes back within minutes is waited for, not spent', () {
      final ModelProvider groq = _settings().providers.byId(Providers.groq)!;
      final CorrectionException soon = LlmClient.errorForStatus(
          429,
          '{"error":{"message":"Rate limit reached on tokens per day (TPD): Limit 200000. Please try again in 1m52s."}}',
          const <String, String>{},
          groq,
          _marker);
      expect(soon.quotaExhausted, isFalse);
      expect(soon.retryAfter, const Duration(seconds: 112));
    });

    test('the limits Groq states and the tokens an answer used are recorded', () async {
      final UsageMonitor usage = UsageMonitor();
      final LlmClient client = _client((http.BaseRequest request, Map<String, dynamic> body) async {
        final String used = 'data: ${jsonEncode(<String, Object?>{
          'choices': <Object?>[],
          'x_groq': <String, Object?>{
            'usage': <String, Object?>{'total_tokens': 1234},
          },
        })}\n\n';
        final List<int> stream = <int>[
          ...await _sse('{"marks": 1}').expand((List<int> b) => b).toList(),
        ];
        final String text = utf8.decode(stream).replaceFirst('data: [DONE]', '${used}data: [DONE]');
        return http.StreamedResponse(Stream<List<int>>.value(utf8.encode(text)), 200, headers: const <String, String>{
          'x-ratelimit-limit-requests': '1000',
          'x-ratelimit-remaining-requests': '999',
        });
      }, usage: usage);
      await client.requestJson(_request(), models: <String>[_marker]);
      expect(usage.limitsOf(_marker)!.requestsLeft, 999);
      expect(usage.today[_marker]!.tokens, 1234);
      expect(usage.dailyLeft(_marker)!.share, closeTo(0.999, 1e-9));

      expect(LlmClient.tokensPerDayFrom(_groqLimit(daily: true)), (limit: 200000, used: 199500));
      expect(LlmClient.tokensPerDayFrom(_groqLimit(daily: false)), isNull);
    });

    test("the window and the wait are read from Groq's wording", () {
      final ModelProvider groq = _settings().providers.byId(Providers.groq)!;
      final CorrectionException minute =
          LlmClient.errorForStatus(429, _groqLimit(daily: false), const <String, String>{}, groq, _marker);
      expect(minute.quotaExhausted, isFalse);
      expect(minute.retryAfter, const Duration(seconds: 4));
      final CorrectionException day =
          LlmClient.errorForStatus(429, _groqLimit(daily: true), const <String, String>{}, groq, _marker);
      expect(day.dailyQuota, isTrue);
      expect(day.retryAfter, const Duration(seconds: 433));
      expect(LlmClient.retryAfterFrom('', const <String, String>{'retry-after': '7'}), const Duration(seconds: 7));
      expect(LlmClient.retryAfterFrom('Please try again in 545ms.', const <String, String>{}),
          const Duration(milliseconds: 545));
      final CorrectionException noWait = LlmClient.errorForStatus(
          429, '{"error":{"message":"Rate limit reached on tokens per minute (TPM). Slow down."}}',
          const <String, String>{}, groq, _marker);
      expect(noWait.retryAfter, isNotNull, reason: 'a minute limit is waited out');
      expect(LlmClient.messageFromErrorBody('{"error":{"message":"bad"}}'), 'bad');
      expect(LlmClient.messageFromErrorBody('<html>'), 'an error page');
    });
  });

  test('every attempt is counted against its model', () async {
    final UsageMonitor usage = UsageMonitor();
    int calls = 0;
    final LlmClient client = _client((http.BaseRequest request, Map<String, dynamic> body) async {
      calls++;
      return calls == 1 ? _status(503, 'busy') : _ok('{"marks": 1}');
    }, usage: usage, settings: _settings(retries: 1));

    await client.requestJson(_request(), models: <String>[_marker]);

    expect(usage.today[_marker]!.requests, 2);
    expect(usage.recent.single.status, CallStatus.succeeded);
  });

  test('a job sends to its own models', () async {
    final List<String> asked = <String>[];
    final LlmClient client = _client((http.BaseRequest request, Map<String, dynamic> body) async {
      asked.add(body['model'] as String);
      return _ok('{"marks": 1}');
    });

    await client.requestRole(ModelRole.checker, _request());

    expect(asked, <String>['qwen/qwen3.8-27b']);
  });

  group('Test connection', () {
    LlmClient answering(int status, Object body) => LlmClient(
          _settings,
          client: MockClient((http.Request request) async => http.Response(jsonEncode(body), status)),
        );

    test('finds the model Groq lists', () async {
      final ({bool ok, String message}) result = await answering(200, <String, Object?>{
        'data': <Object?>[
          <String, Object?>{'id': 'openai/gpt-oss-120b'},
        ],
      }).check(_marker);
      expect(result.ok, isTrue);
    });

    test('says when Groq does not serve it', () async {
      final ({bool ok, String message}) result = await answering(200, <String, Object?>{
        'data': <Object?>[
          <String, Object?>{'id': 'llama-4'},
        ],
      }).check(_marker);
      expect(result.ok, isFalse);
      expect(result.message, contains('does not serve'));
    });

    test('asks for the key', () async {
      final ({bool ok, String message}) result =
          await LlmClient(() => _settings(values: const <String, String>{})).check(_marker);
      expect(result.ok, isFalse);
      expect(result.message, contains(Providers.groqKeyName));
    });
  });
}
