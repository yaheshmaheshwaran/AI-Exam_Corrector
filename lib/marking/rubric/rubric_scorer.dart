import 'dart:math' as math;

import 'package:exam_corrector/core/utils/marks_format.dart';
import 'package:exam_corrector/domain/evidence.dart';
import 'package:exam_corrector/domain/student_answer.dart';
import 'package:exam_corrector/marking/contracts.dart';
import 'package:exam_corrector/marking/rubric/evidence_check.dart';
import 'package:exam_corrector/marking/rubric/rubric.dart';
import 'package:exam_corrector/marking/rubric/strictness.dart';
import 'package:exam_corrector/marking/rubric/verdict.dart';
import 'package:exam_corrector/models/question_result.dart';

/// The rules that turn a verdict into marks, in the paper's strictness
/// mode. The AI never writes a mark:
///
/// - a level the student's own words do not show — the quote is not in the
///   answer — earns nothing, and the teacher is told;
/// - the mode may cap a level: a point only named, or with a slip, cannot
///   be full in Medium or Hard ([MarkingStrictness.cap]);
/// - a point earns its marks × the mode's value of its level
///   ([MarkingStrictness.value]);
/// - a correct point outside the key fills marks the key points did not
///   earn, as far as the mode allows, never more than the question is worth;
/// - the question's mark is rounded to a half mark, as the mode rounds.
class RubricScorer {
  const RubricScorer._();

  /// [task]'s answer marked by [verdict] against [rubric].
  static QuestionResult score({
    required MarkingTask task,
    required Rubric rubric,
    required QuestionVerdict verdict,
    required String model,
    required double reviewThreshold,
    MarkingStrictness strictness = MarkingStrictness.medium,
  }) {
    final StudentAnswer answer = task.answer;
    final String text = answer.text;
    final List<String> reasons = <String>[];
    final MarkingPointSource source = task.markScheme.trim().isNotEmpty
        ? MarkingPointSource.markScheme
        : task.answerKeySource == AnswerKeySource.teacher
            ? MarkingPointSource.teacherKey
            : MarkingPointSource.answerKey;

    // Each point: its level, if the student's words show it.
    int claimed = 0;
    int shown = 0;
    final List<MarkingPoint> points = <MarkingPoint>[];
    final Map<String, double> unearned = <String, double>{};
    for (final RubricPoint p in rubric.points) {
      PointVerdict v = verdict.points[p.id] ?? PointVerdict(id: p.id, level: PointLevel.none);
      if (v.level != PointLevel.none) {
        claimed++;
        if (EvidenceCheck.quoteFound(v.quote, text)) {
          shown++;
        } else {
          reasons.add('${p.id}: the words given for "${_short(p.text)}" are not in the answer, so it earns '
              'nothing — check it.');
          v = v.withLevel(PointLevel.none, reason: 'Judged ${v.level.label}, but the quote was not found in the answer.');
        }
      }
      String rule = '';
      if (strictness.cap(v.flags) case final ({PointLevel level, String why}) cap when v.level.index < cap.level.index) {
        rule = 'Judged ${v.level.label}; ${strictness.label} counts ${cap.level.label} at most: ${cap.why}. ';
        v = v.withLevel(cap.level);
      }
      final double share = strictness.value(v.level);
      final double earned = p.marks * share;
      unearned[p.id] = p.marks - earned;
      if (v.flags.contains(PointFlag.unclearReading) && v.level != PointLevel.none) {
        reasons.add('${p.id} rests on handwriting that was hard to read — check it on the page.');
      }
      points.add(MarkingPoint(
        id: p.id,
        criterion: p.text,
        satisfied: earned > 0,
        marks: earned,
        marksAvailable: p.marks,
        evidenceRegionIds: answer.regionIds,
        source: source,
        note: v.quote,
        level: v.level.name,
        reason: '$rule${v.level.label} · ${strictness.label} = ${(share * 100).toStringAsFixed(share * 100 % 1 == 0 ? 0 : 1)}% '
            'of ${formatMarks(p.marks)}. ${v.reason}'.trim(),
      ));
    }

    // Correct points outside the key: each fills the largest share of marks
    // a key point left unearned, scaled by how well it is made.
    final List<ExtraVerdict> extras = <ExtraVerdict>[
      for (final ExtraVerdict e in verdict.extras)
        if (e.confirmed != false && strictness.creditsExtra(e.level) && EvidenceCheck.quoteFound(e.quote, text)) e,
    ]..sort((ExtraVerdict a, ExtraVerdict b) => b.level.fraction.compareTo(a.level.fraction));
    for (final ExtraVerdict e in extras) {
      final MapEntry<String, double>? gap = unearned.entries
          .where((MapEntry<String, double> u) => u.value > 1e-9)
          .fold<MapEntry<String, double>?>(null, (MapEntry<String, double>? best, MapEntry<String, double> u) =>
              best == null || u.value > best.value ? u : best);
      if (gap == null) break;
      final double credit = gap.value * strictness.value(e.level);
      unearned[gap.key] = gap.value - credit;
      points.add(MarkingPoint(
        id: 'X${points.length - rubric.points.length + 1}',
        criterion: e.text,
        satisfied: credit > 0,
        marks: credit,
        marksAvailable: gap.value,
        evidenceRegionIds: answer.regionIds,
        source: MarkingPointSource.inferred,
        note: e.quote,
        level: e.level.name,
        reason: e.confirmed == null
            ? 'Correct and not in the key (not checked by a second model). Fills marks left by ${gap.key}.'
            : 'Correct and not in the key, confirmed by the checker. Fills marks left by ${gap.key}.',
        extra: true,
      ));
      reasons.add('Credited outside the key: "${_short(e.text)}" (${formatMarks(credit)}).');
    }

    final double raw = math.min(rubric.maximum, points.fold<double>(0, (double s, MarkingPoint p) => s + p.marks));
    final double awarded = strictness.round(raw).clamp(0, rubric.maximum).toDouble();
    final List<String> adjustments = <String>[
      if ((awarded - raw).abs() > 1e-9)
        '${formatMarks(raw)} ${strictness.roundingWords}: ${formatMarks(awarded)} (${strictness.label}).',
      if (rubric.scaled) "The key's points did not add up to the question's marks and were scaled to fit.",
    ];

    final double confidence = <double>[
      verdict.confidence,
      answer.answerConfidence,
      answer.alignmentConfidence,
      if (claimed > 0) shown / claimed,
    ].reduce(math.min);
    if (answer.alignmentConfidence < 0.8) {
      reasons.add('The answer may not all belong to this question — check where it was found.');
    }
    if (confidence < reviewThreshold) {
      reasons.add('Confidence ${(confidence * 100).round()}% is below the review threshold of '
          '${(reviewThreshold * 100).round()}%.');
    }

    return QuestionResult(
      questionNumber: task.question.displayNumber,
      questionId: task.question.questionId,
      questionText: task.question.questionText,
      section: task.question.sectionId,
      maximumMarks: rubric.maximum,
      awardedMarks: awarded,
      studentAnswer: verdict.understood.isEmpty ? text : verdict.understood,
      evaluation: <String>[
        if (verdict.feedback.isNotEmpty) verdict.feedback,
        for (final String w in verdict.wrong) 'Wrong: $w',
      ].join(' '),
      markingPoints: points,
      confidence: confidence,
      needsReview: reasons.isNotEmpty,
      reviewReasons: <String>[...reasons, if (reasons.isNotEmpty) ...answer.flags],
      evidenceRegionIds: answer.regionIds,
      answerPages: answer.pages,
      markingPointsSource: source,
      model: model,
      adjustments: adjustments,
      verdict: verdict.toJson(),
    );
  }

  /// [marks] to the nearest half mark: 0.3 → 0.5, 1.2 → 1, 1.75 → 2.
  static double roundToHalf(double marks) => MarkingStrictness.medium.round(marks);

  /// An answer that only copies the question: nothing earned, no model
  /// asked.
  static QuestionResult copied(MarkingTask task, Rubric rubric) => QuestionResult(
        questionNumber: task.question.displayNumber,
        questionId: task.question.questionId,
        questionText: task.question.questionText,
        section: task.question.sectionId,
        maximumMarks: rubric.maximum,
        awardedMarks: 0,
        studentAnswer: task.answer.text,
        evaluation: 'The answer repeats the question and adds nothing to it.',
        markingPoints: <MarkingPoint>[
          for (final RubricPoint p in rubric.points)
            MarkingPoint(
              id: p.id,
              criterion: p.text,
              satisfied: false,
              marks: 0,
              marksAvailable: p.marks,
              evidenceRegionIds: task.answer.regionIds,
              basis: EvidenceBasis.observed,
              level: PointLevel.none.name,
              reason: 'Only the question is repeated.',
            ),
        ],
        confidence: 0.9,
        evidenceRegionIds: task.answer.regionIds,
        answerPages: task.answer.pages,
        model: copiedBy,
      );

  /// Who marked an answer that only copies the question.
  static const String copiedBy = 'rules';

  static String _short(String text) => text.length > 60 ? '${text.substring(0, 60)}…' : text;
}
