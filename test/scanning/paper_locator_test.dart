import 'package:flutter_test/flutter_test.dart';

import 'package:exam_corrector/domain/paper_snaps.dart';
import 'package:exam_corrector/domain/question_label.dart';
import 'package:exam_corrector/domain/question_paper.dart';
import 'package:exam_corrector/scanning/paper_locator.dart';

/// A page whose lines are 0.05 of the page tall, from 0.1 down.
PageTextInput page(int number, List<String> lines) {
  final StringBuffer text = StringBuffer();
  final List<({double top, double bottom})> rects = <({double top, double bottom})>[];
  for (int i = 0; i < lines.length; i++) {
    final String line = '${lines[i]}\n';
    text.write(line);
    rects.addAll(List<({double top, double bottom})>.filled(line.length, (top: 0.1 + i * 0.05, bottom: 0.14 + i * 0.05)));
  }
  return PageTextInput(number: number, text: text.toString(), rects: rects);
}

Question q(String number, String text) => Question(label: QuestionLabel(<String>[number]), questionText: text);

void main() {
  test('each question is found by its wording, in paper order, and spans its own rows', () {
    final QuestionPaper paper = QuestionPaper(documentId: 'p', questions: <Question>[
      q('1', 'Define an embedded system.'),
      q('2', 'List two sensors used\nin a greenhouse.'),
      q('3', 'Explain PWM.'),
    ]);
    final Map<String, PaperSnap> snaps = const PaperLocator().locateIn(<PageTextInput>[
      page(1, <String>['Section-A', '1 Define an embedded system. R CO1', '2 List two sensors used in a', 'greenhouse. U CO1']),
      page(2, <String>['3 Explain PWM. R CO2']),
    ], paper);
    expect(snaps['Q1']!.pageNumber, 1);
    expect(snaps['Q1']!.box.y, closeTo(0.15 - PaperLocator.pad, 0.001));
    expect(snaps['Q2']!.box.y, closeTo(0.20 - PaperLocator.pad, 0.001));
    expect(snaps['Q2']!.box.bottom, closeTo(0.29 + PaperLocator.pad, 0.001), reason: 'both of its rows');
    expect(snaps['Q3']!.pageNumber, 2);
  });

  test('a question whose wording is not on the paper has no snap', () {
    final Map<String, PaperSnap> snaps = const PaperLocator().locateIn(
      <PageTextInput>[page(1, <String>['1 Define an embedded system.'])],
      QuestionPaper(documentId: 'p', questions: <Question>[q('1', 'Something else entirely.')]),
    );
    expect(snaps, isEmpty);
  });
}
