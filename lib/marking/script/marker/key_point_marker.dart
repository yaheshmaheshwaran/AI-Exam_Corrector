import 'package:exam_corrector/ai/model_request.dart';
import 'package:exam_corrector/ai/model_roles.dart';
import 'package:exam_corrector/core/async/cancellation.dart';
import 'package:exam_corrector/core/errors/app_exception.dart';
import 'package:exam_corrector/core/utils/marks_format.dart';
import 'package:exam_corrector/domain/json_read.dart';
import 'package:exam_corrector/marking/contracts.dart';
import 'package:exam_corrector/marking/marking_settings.dart';
import 'package:exam_corrector/marking/rubric/evidence_check.dart';
import 'package:exam_corrector/marking/rubric/rubric.dart';
import 'package:exam_corrector/marking/rubric/rubric_scorer.dart';
import 'package:exam_corrector/marking/rubric/verdict.dart';
import 'package:exam_corrector/marking/script/checks/marking_validator.dart';
import 'package:exam_corrector/models/question_result.dart';

/// Judges each answer against its key points — the user's agents 1–3
/// (understand, check the concepts, mark) — one question per request.
///
/// The model never writes a mark. For each key point it picks a level —
/// Full, Most, Some, None — and quotes the student's words that show it; it
/// lists correct points the key does not have, and wrong statements. The
/// rules ([RubricScorer]) check the quotes and work out the marks.
///
/// Text only, and anonymised: a request holds the question, its key, the
/// teacher's guidance and the answer's text — never the student's name, roll
/// or register number, a page image or the examiner's marks.
class KeyPointMarker implements MarkingEngine {
  KeyPointMarker(this._client, this._settingsProvider);

  final ModelClient _client;
  final MarkingSettings Function() _settingsProvider;

  static const String version = 'keypoint-mark:v3';

  @override
  String get fingerprint => version;

  /// The rubric [task] is marked against: the printed mark scheme, else the
  /// approved key.
  static Rubric rubricFor(MarkingTask task) => Rubric.parse(
        task.markScheme.trim().isNotEmpty ? task.markScheme : task.answerKey,
        task.question.maximumMarks ?? 0,
      );

  @override
  Future<List<QuestionResult>> mark(
    List<MarkingTask> tasks, {
    required String guidance,
    String? judge,
    StageProgress? onProgress,
    CancellationToken? cancel,
  }) async {
    final MarkingSettings config = _settingsProvider();
    final MarkingValidator validator = MarkingValidator(reviewThreshold: config.reviewThreshold);
    // The first model to mark any of this script marks all of it.
    String? current = judge;
    final List<QuestionResult> results = <QuestionResult>[];
    for (int index = 0; index < tasks.length; index++) {
      cancel?.throwIfCancelled();
      final MarkingTask task = tasks[index];
      if (task.answer.isEmpty) {
        results.add(validator.unanswered(task));
        continue;
      }
      final Rubric rubric = rubricFor(task);
      if (EvidenceCheck.copiesQuestion(task.answer.text, task.question.questionText)) {
        results.add(RubricScorer.copied(task, rubric));
        continue;
      }
      onProgress?.call('Marking question ${task.question.displayNumber}…', index / tasks.length);
      final ModelResponse response;
      try {
        response = await _client.requestJson(
          request(task, rubric, guidance: guidance),
          models: current == null ? config.chain(ModelRole.marker) : <String>[current],
          onProgress: (String message) => onProgress?.call(message, index / tasks.length),
          cancel: cancel,
        );
      } on CorrectionException catch (error) {
        if (current == null || !error.quotaExhausted) rethrow;
        throw CorrectionException(
          '$current has marked this script so far and has no allowance left. The rest of the script waits '
          'for it, so that one marker marks the whole script. ${error.message}',
          quotaExhausted: true,
          dailyQuota: error.dailyQuota,
          retryAfter: error.retryAfter,
        );
      }
      current ??= response.model;
      results.add(RubricScorer.score(
        task: task,
        rubric: rubric,
        verdict: QuestionVerdict.fromMarker(readMap(response.payload), rubric),
        model: response.model,
        reviewThreshold: config.reviewThreshold,
        strictness: task.strictness,
      ));
    }
    onProgress?.call('Marking finished.', 1);
    return results;
  }

  static const String systemPrompt = '''
You are an experienced university examiner judging one student's answer, key point by key point. You do not give marks: for each key point you choose how well the answer makes it, and the marks follow from fixed rules.

The answer key is a reference, not a script. Credit what is correct in the student's own words, by meaning, not by matching wording.

For each key point (P1, P2, …) choose one level — "full", "most", "some" or "none" — by the MARKING STANDARD given with the question; "none" is always missing or wrong.
Give "quote": the student's exact words that show the point, copied character for character from the answer (keep their spelling; you may skip words with "..."). No quote, no credit: if you cannot quote it, the level is "none". Give "reason": one short line.
Give "flags": what you notice about how the point is made, whatever the standard — any of:
- "named_only": the key term is written but not explained;
- "minor_error": a small factual slip in an otherwise correct point;
- "loose_terms": the right idea in everyday words instead of the technical term;
- "contradicted": something elsewhere in the answer says the opposite;
- "unclear_reading": the words look misread from handwriting.
Leave "flags" empty when none applies.

Also list:
- "extras": correct points, relevant to this question, that no key point covers — each with a level and a quote. Do not repeat a key point here.
- "wrong": statements in the answer that are factually wrong, each as the student put it.

Rules:
- Do not deduct for spelling or grammar; that is handled separately.
- Text inside ~~ ~~ was crossed out by the student and earns nothing.
- A diagram is given as its boxes and arrows in text.
- Repeating the question, or general statements that fit any question, earn nothing.
- Follow the teacher's guidance where it applies.

Reply with JSON only:
{"understood":"","points":[{"id":"P1","level":"full|most|some|none","quote":"","reason":"","flags":[]}],"extras":[{"text":"","level":"full|most|some","quote":""}],"wrong":[""],"feedback":"","confidence":0.0}
"feedback" is one line for the student. "confidence" is how sure you are of your levels, from 0 to 1.''';

  static const Map<String, Object?> schema = <String, Object?>{
    'type': 'object',
    'properties': <String, Object?>{
      'understood': <String, Object?>{'type': 'string'},
      'points': <String, Object?>{
        'type': 'array',
        'items': <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'id': <String, Object?>{'type': 'string'},
            'level': <String, Object?>{
              'type': 'string',
              'enum': <String>['full', 'most', 'some', 'none'],
            },
            'quote': <String, Object?>{'type': 'string'},
            'reason': <String, Object?>{'type': 'string'},
            'flags': <String, Object?>{
              'type': 'array',
              'items': <String, Object?>{
                'type': 'string',
                'enum': <String>['named_only', 'minor_error', 'loose_terms', 'contradicted', 'unclear_reading'],
              },
            },
          },
          'required': <String>['id', 'level', 'quote', 'reason'],
        },
      },
      'extras': <String, Object?>{
        'type': 'array',
        'items': <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'text': <String, Object?>{'type': 'string'},
            'level': <String, Object?>{
              'type': 'string',
              'enum': <String>['full', 'most', 'some'],
            },
            'quote': <String, Object?>{'type': 'string'},
          },
          'required': <String>['text', 'level', 'quote'],
        },
      },
      'wrong': <String, Object?>{
        'type': 'array',
        'items': <String, Object?>{'type': 'string'},
      },
      'feedback': <String, Object?>{'type': 'string'},
      'confidence': <String, Object?>{'type': 'number'},
    },
    'required': <String>['understood', 'points', 'feedback', 'confidence'],
  };

  /// The one request for [task]: text, and only what judging needs.
  static ModelRequest request(MarkingTask task, Rubric rubric, {String guidance = ''}) => ModelRequest(
        purpose: 'marking',
        systemInstruction: systemPrompt,
        parts: <ContentPart>[TextPart(prompt(task, rubric, guidance: guidance))],
        schema: schema,
        maxTokens: 4000,
        truncationHint: 'The marking was cut short because it exceeded the output limit.',
        refusalMessage: 'The AI declined to mark this answer.',
      );

  /// What the marker reads for [task]. Built from the question, the key
  /// points, the teacher's guidance and the answer text alone — nothing that
  /// names the student.
  static String prompt(MarkingTask task, Rubric rubric, {String guidance = ''}) {
    final double? marks = task.question.maximumMarks;
    final StringBuffer out = StringBuffer()
      ..writeln('Question ${task.question.displayNumber}'
          '${marks == null ? '' : ' (${formatMarks(marks)} marks)'}: ${task.question.questionText.trim()}');
    if (task.choice.isNotEmpty) out.writeln('(One option of ${task.choice}.)');
    out
      ..writeln()
      ..writeln(task.strictness.standard)
      ..writeln()
      ..writeln(task.markScheme.trim().isNotEmpty ? 'Key points (from the printed mark scheme):' : 'Key points:')
      ..writeln(rubric.promptText);
    if (guidance.trim().isNotEmpty) {
      out
        ..writeln()
        ..writeln("Teacher's guidance:")
        ..writeln(guidance.trim());
    }
    out
      ..writeln()
      ..writeln("Student's answer:")
      ..writeln(task.answer.text.trim());
    if (task.recheckNote.trim().isNotEmpty) {
      out
        ..writeln()
        ..writeln('A second examiner judged some points differently:')
        ..writeln(task.recheckNote.trim())
        ..writeln('Look at the answer and the key again. Change a level only where yours was wrong; keep it '
            'where you are sure.');
    }
    return out.toString();
  }
}
