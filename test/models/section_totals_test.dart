import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:exam_corrector/domain/evidence.dart';
import 'package:exam_corrector/domain/exam_assessment.dart';
import 'package:exam_corrector/domain/exam_document.dart';
import 'package:exam_corrector/domain/processing_job.dart';
import 'package:exam_corrector/domain/question_paper.dart';
import 'package:exam_corrector/domain/student_answer.dart';
import 'package:exam_corrector/domain/teacher_review.dart';
import 'package:exam_corrector/models/correction_result.dart';
import 'package:exam_corrector/models/question_result.dart';
import 'package:exam_corrector/models/section_totals.dart';
import 'package:exam_corrector/services/export/report_exporter.dart';

import '../marking/marking_fakes.dart';

/// Section A: 1 [2], 2 [2]. Section B: 3 [10] OR 4 [10].
final QuestionPaper paper = QuestionPaper(
  documentId: 'paper',
  sections: const <QuestionSection>[
    QuestionSection(sectionId: 'A', title: 'Section-A', instructions: 'Answer all questions', statedMarks: 4),
    QuestionSection(sectionId: 'B', title: 'Long answers', statedMarks: 10),
  ],
  questions: <Question>[
    question('1', section: 'A'),
    question('2', section: 'A'),
    question('3', marks: 10, section: 'B'),
    question('4', marks: 10, section: 'B'),
  ],
  choices: const <QuestionChoice>[
    QuestionChoice(options: <List<String>>[<String>['Q3'], <String>['Q4']]),
  ],
);

QuestionResult marked(String n, double awarded, double maximum, String section,
        {bool counted = true, bool review = false}) =>
    QuestionResult(
      questionNumber: n,
      questionId: 'Q$n',
      section: section,
      maximumMarks: maximum,
      awardedMarks: awarded,
      studentAnswer: 'answer',
      evaluation: 'ok',
      needsReview: review,
      counted: counted,
    );

final CorrectionResult result = CorrectionResult.fromQuestions(<QuestionResult>[
  marked('1', 2, 2, 'A'),
  marked('2', 1, 2, 'A', review: true),
  marked('3', 7, 10, 'B'),
  marked('4', 9, 10, 'B', counted: false),
]);

ExamAssessment assessment() => ExamAssessment(
      job: const ProcessingJob(jobId: 'job', stage: ProcessingStage.completed),
      answerSheet: document(<ExamPage>[page(1)]),
      questionPaper: paper,
      evidence: const EvidenceSet(handwriting: <String, HandwritingEvidence>{}),
      alignment: const AlignmentResult(segments: <AnswerSegment>[], alignments: <String, QuestionAlignment>{}),
      answers: const <String, StudentAnswer>{},
      result: result,
    );

void main() {
  group('section totals', () {
    test('add up each section, leaving out the OR alternative that does not count', () {
      final List<SectionTotal> sections =
          SectionTotal.of(result, const TeacherReviewBook(), paper);

      expect(sections.map((SectionTotal s) => s.sectionId), <String>['A', 'B']);
      expect(sections.first.awarded, 3);
      expect(sections.first.maximum, 4);
      expect(sections.first.toReview, 1);
      expect(sections.last.awarded, 7);
      expect(sections.last.maximum, 10);
      expect(sections.last.questionIds, <String>['Q3', 'Q4']);
      // They add up to the paper's total.
      expect(sections.fold<double>(0, (double a, SectionTotal s) => a + s.awarded), result.totalMarks);
    });

    test("use the teacher's mark where it replaced the AI's", () {
      final TeacherReviewBook reviews = const TeacherReviewBook().withReview(
        TeacherReview(
          questionId: 'Q2',
          status: ReviewStatus.overridden,
          aiMarks: 1,
          teacherMarks: 2,
          timestamp: DateTime(2026),
        ),
      );
      final SectionTotal a = SectionTotal.of(result, reviews, paper).first;
      expect(a.awarded, 4);
      expect(a.aiAwarded, 3);
      expect(a.toReview, 0);
    });

    test('name sections without repeating themselves', () {
      expect(SectionTotal.titleFor('A', paper.section('A')), 'Section A');
      expect(SectionTotal.titleFor('B', paper.section('B')), 'Section B · Long answers');
      expect(SectionTotal.titleFor('C', const QuestionSection(sectionId: 'C', title: 'PART - C')), 'Part C');
      expect(SectionTotal.titleFor(null, null), 'Other questions');
    });

    test('a paper without sections has none to show', () {
      final QuestionPaper plain = paperOf(<Question>[question('1'), question('2')]);
      final CorrectionResult plainResult = CorrectionResult.fromQuestions(<QuestionResult>[
        const QuestionResult(questionNumber: '1', questionId: 'Q1', maximumMarks: 2, awardedMarks: 1, studentAnswer: '', evaluation: ''),
      ]);
      expect(SectionTotal.of(plainResult, const TeacherReviewBook(), plain), isEmpty);
      expect(SectionTotal.ofPaper(plain), isEmpty);
    });

    test('before marking, a section is worth one OR alternative', () {
      final List<SectionTotal> sections = SectionTotal.ofPaper(paper);
      expect(sections.map((SectionTotal s) => s.maximum), <double>[4, 10]);
    });
  });

  group('exports', () {
    const ReportExporter exporter = ReportExporter();

    test('the CSV has a subtotal after each section', () {
      final List<String> lines =
          exporter.export(assessment(), const TeacherReviewBook(), ReportFormat.csv).trim().split('\n');
      expect(lines[3], startsWith('answers.pdf,SUBTOTAL,A,4,3,,3'));
      expect(lines[6], startsWith('answers.pdf,SUBTOTAL,B,10,7,,7'));
      expect(lines.last, contains('TOTAL'));
    });

    test('the JSON lists the sections', () {
      final Map<String, Object?> json = jsonDecode(
        exporter.export(assessment(), const TeacherReviewBook(), ReportFormat.json),
      ) as Map<String, Object?>;
      final List<Object?> sections = json['sections']! as List<Object?>;
      expect(sections, hasLength(2));
      expect((sections.first! as Map<String, Object?>)['awarded'], 3);
      // Not timed, so not claimed.
      expect(json.containsKey('markingTimeMs'), isFalse);
    });

    test('the JSON says how long marking took', () {
      final ExamAssessment timed = assessment().copyWith(
        job: const ProcessingJob(jobId: 'job', stage: ProcessingStage.completed, elapsed: Duration(seconds: 84)),
      );
      final Map<String, Object?> json = jsonDecode(
        exporter.export(timed, const TeacherReviewBook(), ReportFormat.json),
      ) as Map<String, Object?>;
      expect(json['markingTimeMs'], 84000);
    });

    test('the HTML heads each section with its total', () {
      final String html = exporter.export(assessment(), const TeacherReviewBook(), ReportFormat.html);
      expect(html, contains('<tr class="section"><td colspan="4">Section A</td><td class="n">3 / 4</td></tr>'));
      expect(html, contains('Section B · Long answers: 7 / 10'));
    });

  });

}
