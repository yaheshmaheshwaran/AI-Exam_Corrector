import 'package:exam_corrector/ai/ai_settings.dart';
import 'package:exam_corrector/ai/model_roles.dart';

/// How much one request may carry.
class RequestLimits {
  const RequestLimits({required this.questionsPerRequest, required this.questionPaperPages});

  /// Questions keyed in one request.
  final int questionsPerRequest;

  /// Pages of a question paper structured at once.
  final int questionPaperPages;
}

/// What the marking pipeline needs to know beyond the AI layer's settings:
/// how hard to think, how much to send at once, and when a mark goes to the
/// teacher for review.
class MarkingSettings {
  const MarkingSettings({
    required this.ai,
    this.effort = 'high',
    this.maxTokens = 32000,
    this.reviewThreshold = 0.7,
    this.uncertainBelow = 0.9,
  });

  final AiSettings ai;

  /// Reasoning effort for judgement — the answer key.
  final String effort;

  /// The longest answer asked for when writing a key.
  final int maxTokens;

  /// A mark the marker is less sure of than this goes to the teacher.
  final double reviewThreshold;

  /// Writing read with less confidence than this is flagged.
  final double uncertainBelow;

  List<String> chain(ModelRole role) => ai.roles.chain(role);

  static const RequestLimits _limits = RequestLimits(questionsPerRequest: 30, questionPaperPages: 20);

  /// Limits for a request to [models].
  RequestLimits limitsForChain(List<String> models) => _limits;
}
