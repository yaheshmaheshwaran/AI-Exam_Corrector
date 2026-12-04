import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:exam_corrector/domain/question_paper.dart';
import 'package:exam_corrector/marking/exam/question_paper/question_paper_parser.dart';
import 'package:exam_corrector/marking/exam/question_paper/table_paper_parser.dart';

void main() {
  // The IoT CIAT paper's text as the app extracts it (user_inputs/qus/).
  final String iot = File('test/fixtures/iot_question_paper.txt').readAsStringSync();

  test('the IoT paper: 26 questions, three sections, three OR choices, 60 marks', () {
    final QuestionPaper paper = const TablePaperParser().parse(iot)!;
    expect(HeuristicQuestionPaperParser.isTrustworthy(paper), isTrue, reason: paper.warnings.join('\n'));
    expect(paper.markable.map((Question q) => q.displayNumber), <String>[
      for (int n = 1; n <= 20; n++) '$n',
      '21(a)', '21(b)', '22(a)', '22(b)', '23(a)', '23(b)',
    ]);
    expect(paper.sections.map((QuestionSection s) => s.statedMarks), <double>[10, 20, 30]);
    expect(paper.totalMarks, 60);
    expect(paper.statedTotal, 60);
    expect(paper.choices.map((QuestionChoice c) => c.options), <List<List<String>>>[
      <List<String>>[<String>['Q21a'], <String>['Q21b']],
      <List<String>>[<String>['Q22a'], <String>['Q22b']],
      <List<String>>[<String>['Q23a'], <String>['Q23b']],
    ]);
  });

  test('marks come from the section formula, or from the Marks column when it has one', () {
    final QuestionPaper paper = const TablePaperParser().parse(iot)!;
    double marks(String id) => paper.byId(id)!.maximumMarks!;
    expect(marks('Q1'), 1);
    expect(marks('Q11'), 2);
    expect(marks('Q21b'), 12);
    expect(marks('Q23a'), 6);
  });

  test('MCQ options stay in the question; the RBT and CO cells do not', () {
    final QuestionPaper paper = const TablePaperParser().parse(iot)!;
    final Question one = paper.byId('Q1')!;
    expect(one.subQuestions, isEmpty);
    expect(one.questionText, contains('b) A dedicated application'));
    expect(paper.byId('Q11')!.questionText, 'List four important characteristics of an embedded system.');
    expect(paper.byId('Q21b')!.questionText, startsWith('Smart greenhouse systems'));
    expect(paper.byId('Q21b')!.questionText, isNot(contains('CO1')));
    expect(paper.byId('Q1')!.sectionId, 'A');
    expect(paper.byId('Q23b')!.sectionId, 'C');
  });

  test('a paper whose totals disagree is not trusted (the AI then checks it)', () {
    final QuestionPaper paper = const TablePaperParser().parse(iot.replaceFirst('Maximum Marks: 60', 'Maximum Marks: 70'))!;
    expect(HeuristicQuestionPaperParser.isTrustworthy(paper), isFalse);
    expect(paper.warnings.single, contains('70'));
  });

  test('text not laid out as a table is left to the general parser', () {
    expect(
      const TablePaperParser().parse('1. Define osmosis. [2]\n2. Explain diffusion with an example. [5]\n'
          '3. (a) What is a cell? [2]\n(b) Name two organelles. [2]'),
      isNull,
    );
  });
}
