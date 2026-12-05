/// Where a model runs: one OpenAI-compatible server.
///
/// Marklume uses one provider, Groq's free tier (chosen 2026-12-04: Gemini's
/// free tier is off for the teacher's projects, Mistral's free API ended in
/// November 2026, and NVIDIA's free service took over ten minutes a script).
/// What differs between providers is the address, the key, and how the
/// server behaves — whether it holds an answer to a JSON Schema, how long it
/// may stay silent, whether its allowance is a day's.
class ModelProvider {
  const ModelProvider({
    required this.id,
    required this.label,
    required this.baseUrl,
    this.apiKey,
    this.keyName,
    this.jsonSchema = true,
    this.sendsEffort = false,
    this.dailyAllowance = false,
    this.maxAnswerTokens = 8192,
    this.headerTimeout = const Duration(seconds: 90),
    this.idleTimeout = const Duration(seconds: 120),
    this.totalTimeout = const Duration(minutes: 15),
  });

  /// The prefix that names it in a model name: `groq` in
  /// `groq/openai/gpt-oss-120b`.
  final String id;

  /// What the teacher calls it.
  final String label;

  /// Everything before `/chat/completions`.
  final String? baseUrl;
  final String? apiKey;

  /// The setting that holds its key, for messages.
  final String? keyName;

  /// Whether it accepts `response_format: json_schema`; otherwise it is asked
  /// for a JSON object, with the schema written into the instruction.
  final bool jsonSchema;

  /// Whether `reasoning_effort` is sent: only where the server is known to
  /// accept it.
  final bool sendsEffort;

  /// Whether a spent allowance lasts until the provider's day resets, rather
  /// than a few minutes.
  final bool dailyAllowance;

  /// The longest answer it is asked for.
  final int maxAnswerTokens;

  /// How long to wait for it to start answering.
  final Duration headerTimeout;

  /// How long it may stay silent mid-answer.
  final Duration idleTimeout;

  /// How long one answer may take in all. A server that hangs is given up on
  /// rather than waited on.
  final Duration totalTimeout;

  bool get isConfigured => (baseUrl?.isNotEmpty ?? false) && (apiKey?.isNotEmpty ?? false);

  /// The model's name on the server: [model] without this provider's prefix.
  String modelId(String model) => model.startsWith('$id/') ? model.substring(id.length + 1) : model;
}

/// A model name split into its provider and the server's own name for it.
///
/// Only the first slash separates them: `groq/openai/gpt-oss-120b` is
/// `openai/gpt-oss-120b` on Groq.
({String provider, String model})? parseModelName(String name) {
  final String trimmed = name.trim();
  final int slash = trimmed.indexOf('/');
  if (slash <= 0 || slash == trimmed.length - 1) return null;
  return (provider: trimmed.substring(0, slash), model: trimmed.substring(slash + 1));
}

/// The providers Marklume can use, configured from settings.
class Providers {
  const Providers(this._byId);

  final Map<String, ModelProvider> _byId;

  static const String groq = 'groq';
  static const String groqKeyName = 'GROQ_API_KEY';
  static const String defaultGroqUrl = 'https://api.groq.com/openai/v1';

  /// Every provider, configured or not, in a fixed order.
  Iterable<ModelProvider> get all => _byId.values;

  ModelProvider? byId(String id) => _byId[id];

  /// The provider [model] names, or null when its prefix names none.
  ModelProvider? of(String model) {
    final ({String provider, String model})? name = parseModelName(model);
    return name == null ? null : _byId[name.provider];
  }

  /// Builds every provider from settings; [read] returns null for a setting
  /// that is not there.
  static Providers fromSettings(String? Function(String key) read) => Providers(<String, ModelProvider>{
        groq: ModelProvider(
          id: groq,
          label: 'Groq',
          baseUrl: defaultGroqUrl,
          apiKey: read(groqKeyName),
          keyName: groqKeyName,
          // The free tier counts tokens per day as well as requests, and
          // tokens per minute: a per-minute limit is waited out, a daily one
          // waits for tomorrow.
          dailyAllowance: true,
          jsonSchema: false,
          maxAnswerTokens: 8192,
          headerTimeout: const Duration(seconds: 60),
          idleTimeout: const Duration(seconds: 60),
          totalTimeout: const Duration(minutes: 5),
        ),
      });
}
