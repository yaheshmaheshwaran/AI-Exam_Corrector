import 'package:flutter_test/flutter_test.dart';

import 'package:exam_corrector/ai/ai_settings.dart';
import 'package:exam_corrector/ai/model_roles.dart';
import 'package:exam_corrector/ai/providers.dart';

void main() {
  test('a new install has the chosen models and asks for the Groq key', () {
    final AiSettings settings = AiSettings.fromMap(const <String, String>{});

    expect(settings.roles.prep.first, 'groq/openai/gpt-oss-120b');
    expect(settings.roles.marker.first, 'groq/openai/gpt-oss-120b');
    expect(settings.roles.checker.first, 'groq/qwen/qwen3.8-27b', reason: 'another family checks');
    expect(settings.retries, AiSettings.defaultRetries);
    expect(settings.warnings, isEmpty);
    expect(settings.hasModelAccess, isFalse);
    expect(settings.providers.all.map((ModelProvider p) => p.id), <String>[Providers.groq]);
  });

  test('a Groq key alone gives access: it writes the key, marks and checks', () {
    expect(AiSettings.fromMap(const <String, String>{Providers.groqKeyName: 'k'}).hasModelAccess, isTrue);
  });

  test('the environment beats saved settings and .env', () {
    final AiSettings settings = AiSettings.fromMap(
      const <String, String>{Providers.groqKeyName: 'from-env'},
      fallback: const <String, String>{Providers.groqKeyName: 'from-file'},
    );
    expect(settings.providers.byId(Providers.groq)!.apiKey, 'from-env');
  });

  test("each job's models are read in order, and a job not set keeps its default", () {
    final AiSettings settings = AiSettings.fromMap(const <String, String>{
      'EXAM_CORRECTOR_CHECKER_MODELS': ' groq/qwen/qwen3.8-27b , groq/meta/llama-5 ,',
    });
    expect(settings.roles.chain(ModelRole.checker), <String>['groq/qwen/qwen3.8-27b', 'groq/meta/llama-5']);
    expect(settings.roles.marker, ModelRoles.defaults.marker);
  });

  test('a setting that cannot be used never stops the app: it is named and defaulted', () {
    final AiSettings settings = AiSettings.fromMap(const <String, String>{
      AiSettings.retriesName: 'lots',
      'EXAM_CORRECTOR_MARKER_MODELS': 'gpt-oss-120b',
    });
    expect(settings.retries, AiSettings.defaultRetries);
    expect(settings.warnings, hasLength(2));
    expect(settings.warnings.first, contains(AiSettings.retriesName));
    expect(settings.warnings.last, contains('"gpt-oss-120b" (marking)'));
  });

  test('the reading server address is kept as given', () {
    expect(AiSettings.fromMap(const <String, String>{AiSettings.ocrServerName: 'http://127.0.0.1:8000/k/dev'}).hasOcrServer,
        isTrue);
    expect(AiSettings.fromMap(const <String, String>{}).hasOcrServer, isFalse);
  });
}
