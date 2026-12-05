import 'package:flutter_test/flutter_test.dart';

import 'package:exam_corrector/domain/evidence.dart';
import 'package:exam_corrector/domain/page_region.dart';
import 'package:exam_corrector/domain/student_answer.dart';
import 'package:exam_corrector/marking/contracts.dart';
import 'package:exam_corrector/marking/rubric/rubric.dart';
import 'package:exam_corrector/marking/rubric/rubric_scorer.dart';
import 'package:exam_corrector/marking/rubric/strictness.dart';
import 'package:exam_corrector/marking/rubric/verdict.dart';
import 'package:exam_corrector/marking/script/marker/key_point_marker.dart';
import 'package:exam_corrector/models/question_result.dart';

import 'marking_fakes.dart';

const String _answer = 'setup() initialises the pins. loop() runs again and again. if else decides the light. '
    'delay() waits. digitalWrite turns on the LED.';

MarkingTask _task(MarkingStrictness mode) => MarkingTask(
      question: question('22a', marks: 12, text: 'Explain the Arduino functions in a traffic light controller.'),
      answer: StudentAnswer(
        questionId: 'Q22a',
        pages: const <int>[6],
        regionIds: const <String>['r1'],
        textEvidence: const <TextEvidenceItem>[
          TextEvidenceItem(
            regionId: 'r1',
            pageNumber: 6,
            type: RegionType.handwrittenAnswer,
            text: _answer,
            rawText: _answer,
            confidence: 0.95,
            source: ReadingSource.ocrServer,
          ),
        ],
        answerConfidence: 0.95,
        alignmentConfidence: 1,
      ),
      answerKey: '- setup() [2]\n- loop() [2]\n- if-else [2]\n- delay() [2]\n- Digital I/O [2]\n- Integration [2]',
      strictness: mode,
    );

/// The worked example of the plan: Full, Full, Some, Some, Most (loose
/// wording), None.
QuestionResult _scored(MarkingStrictness mode) {
  PointVerdict v(String id, PointLevel level, String quote, [Set<PointFlag> flags = const <PointFlag>{}]) =>
      PointVerdict(id: id, level: level, quote: quote, flags: flags);
  final MarkingTask task = _task(mode);
  return RubricScorer.score(
    task: task,
    rubric: KeyPointMarker.rubricFor(task),
    verdict: QuestionVerdict(points: <String, PointVerdict>{
      'P1': v('P1', PointLevel.full, 'setup() initialises the pins'),
      'P2': v('P2', PointLevel.full, 'loop() runs again and again'),
      'P3': v('P3', PointLevel.some, 'if else decides the light'),
      'P4': v('P4', PointLevel.some, 'delay() waits'),
      'P5': v('P5', PointLevel.most, 'digitalWrite turns on the LED', <PointFlag>{PointFlag.looseTerms}),
      'P6': v('P6', PointLevel.none, ''),
    }),
    model: 'm',
    reviewThreshold: 0.5,
    strictness: mode,
  );
}

void main() {
  group('the modes', () {
    test('Full and None are the same in every mode; partial levels move half a band', () {
      for (final MarkingStrictness mode in MarkingStrictness.values) {
        expect(mode.value(PointLevel.full), 1);
        expect(mode.value(PointLevel.none), 0);
      }
      expect(MarkingStrictness.easy.value(PointLevel.most), (0.75 + 1) / 2);
      expect(MarkingStrictness.easy.value(PointLevel.some), (0.5 + 0.75) / 2);
      expect(MarkingStrictness.hard.value(PointLevel.most), (0.5 + 0.75) / 2);
      expect(MarkingStrictness.hard.value(PointLevel.some), (0 + 0.5) / 2);
      expect(MarkingStrictness.medium.value(PointLevel.most), 0.75);
      expect(MarkingStrictness.medium.value(PointLevel.some), 0.5);
    });

    test('rounding: up in Easy, nearest in Medium, down in Hard — and exact halves stay put', () {
      expect(MarkingStrictness.easy.round(8.25), 8.5);
      expect(MarkingStrictness.medium.round(8.25), 8.5);
      expect(MarkingStrictness.medium.round(8.2), 8);
      expect(MarkingStrictness.hard.round(8.25), 8);
      for (final MarkingStrictness mode in MarkingStrictness.values) {
        expect(mode.round(7.5), 7.5);
        expect(mode.round(2.9999999), 3);
      }
    });

    test('caps: none in Easy; named-only and slips in Medium; loose wording and contradictions too in Hard', () {
      expect(MarkingStrictness.easy.cap(<PointFlag>{PointFlag.namedOnly, PointFlag.contradicted}), isNull);
      expect(MarkingStrictness.medium.cap(<PointFlag>{PointFlag.namedOnly})!.level, PointLevel.some);
      expect(MarkingStrictness.medium.cap(<PointFlag>{PointFlag.minorError})!.level, PointLevel.most);
      expect(MarkingStrictness.medium.cap(<PointFlag>{PointFlag.looseTerms}), isNull);
      expect(MarkingStrictness.hard.cap(<PointFlag>{PointFlag.looseTerms})!.level, PointLevel.most);
      expect(MarkingStrictness.hard.cap(<PointFlag>{PointFlag.contradicted})!.level, PointLevel.none);
    });

    test('extras: Hard credits only one made in full', () {
      expect(MarkingStrictness.easy.creditsExtra(PointLevel.some), isTrue);
      expect(MarkingStrictness.medium.creditsExtra(PointLevel.most), isTrue);
      expect(MarkingStrictness.hard.creditsExtra(PointLevel.most), isFalse);
      expect(MarkingStrictness.hard.creditsExtra(PointLevel.full), isTrue);
    });

    test('spelling: none in Easy; Hard reaches the most sooner', () {
      expect(MarkingStrictness.easy.spellingSteps, isNull);
      final List<String> four = <String>['a', 'b', 'c', 'd'];
      final ({int some, int half, int all}) medium = MarkingStrictness.medium.spellingSteps!;
      final ({int some, int half, int all}) hard = MarkingStrictness.hard.spellingSteps!;
      expect(SpellingSuggestion.suggest(four, 12, half: medium.half, all: medium.all)!.deduction, 1);
      expect(SpellingSuggestion.suggest(four, 12, half: hard.half, all: hard.all)!.deduction, 2);
    });

    test('the AI is given the mode\'s standard', () {
      final MarkingTask task = _task(MarkingStrictness.hard);
      expect(KeyPointMarker.prompt(task, KeyPointMarker.rubricFor(task)), contains('MARKING STANDARD: HARD'));
      expect(KeyPointMarker.prompt(task.recheck('x'), KeyPointMarker.rubricFor(task)), contains('MARKING STANDARD: HARD'));
      expect(MarkingStrictness.fromWire('unknown'), MarkingStrictness.medium);
    });
  });

  group('the worked example (22(a), 6 points × 2)', () {
    test('Easy 8.5 ≥ Medium 7.5 ≥ Hard 6, each mark explained', () {
      final QuestionResult easy = _scored(MarkingStrictness.easy);
      final QuestionResult medium = _scored(MarkingStrictness.medium);
      final QuestionResult hard = _scored(MarkingStrictness.hard);
      expect(easy.awardedMarks, 8.5);
      expect(medium.awardedMarks, 7.5);
      expect(hard.awardedMarks, 6);
      expect(medium.markingPoints[2].reason, startsWith('Some · Medium = 50% of 2'));
      expect(hard.markingPoints[2].reason, startsWith('Some · Hard = 25% of 2'));
      expect(easy.adjustments.single, contains('rounded up to a half mark'));
      expect(hard.adjustments.single, contains('rounded down to a half mark'));
    });

    test('in Hard, a full point in loose wording is capped at Most, and says why', () {
      const PointVerdict loose = PointVerdict(
        id: 'P5',
        level: PointLevel.full,
        quote: 'digitalWrite turns on the LED',
        flags: <PointFlag>{PointFlag.looseTerms},
      );
      QuestionResult score(MarkingStrictness mode) {
        final MarkingTask task = _task(mode);
        return RubricScorer.score(
          task: task,
          rubric: KeyPointMarker.rubricFor(task),
          verdict: QuestionVerdict(points: <String, PointVerdict>{'P5': loose}),
          model: 'm',
          reviewThreshold: 0.5,
          strictness: mode,
        );
      }

      expect(score(MarkingStrictness.medium).markingPoints[4].marks, 2);
      final MarkingPoint hard = score(MarkingStrictness.hard).markingPoints[4];
      expect(hard.level, 'most');
      expect(hard.marks, 1.25);
      expect(hard.reason, contains('Hard counts Most at most: loose wording'));
    });
  });
}
