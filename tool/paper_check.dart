// Prints the question list the rules make of a question paper: what Marklume
// maps a script against. No AI is asked.
//
//   EXAM_CORRECTOR_PDF="user_inputs/qus/IoT Question Paper-3.pdf" flutter test tool/paper_check.dart
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:exam_corrector/domain/exam_document.dart';
import 'package:exam_corrector/domain/question_paper.dart';
import 'package:exam_corrector/marking/contracts.dart';
import 'package:exam_corrector/domain/paper_snaps.dart';
import 'package:exam_corrector/marking/document_reader.dart';
import 'package:exam_corrector/scanning/paper_locator.dart';
import 'package:exam_corrector/marking/exam/question_paper/question_paper_parser.dart';
import 'package:exam_corrector/marking/exam/question_paper/table_paper_parser.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('question list from the rules', () async {
    final String path = Platform.environment['EXAM_CORRECTOR_PDF'] ?? 'user_inputs/qus/IoT Question Paper-3.pdf';
    final String? text = await const DocumentReader().textIfPresent(path);
    if (Platform.environment['SHOW_TEXT'] == '1') stdout.writeln('=== text\n$text\n=== end text');
    if (text == null) {
      stdout.writeln('No text layer: a scanned paper goes to the OCR server.');
      return;
    }
    final SelectedDocument doc = SelectedDocument(
      filePath: path,
      fileName: path.split('/').last,
      contentHash: 'check',
      role: DocumentRole.questionPaper,
      source: DocumentSource.textLayer,
      pageCount: 0,
      byteCount: 0,
    );
    final QuestionPaper? tabled = const TablePaperParser().parse(text, documentId: 'check');
    stdout.writeln('table layout: ${tabled != null}');
    final QuestionPaper paper = tabled ??
        await const HeuristicQuestionPaperParser().extract(QuestionPaperSourceData(document: doc, text: text));
    stdout.writeln('trustworthy: ${HeuristicQuestionPaperParser.isTrustworthy(paper)}');
    stdout.writeln('total: ${paper.totalMarks} (stated ${paper.statedTotal})');
    for (final QuestionSection s in paper.sections) {
      stdout.writeln('section ${s.sectionId}: ${s.title} (${s.statedMarks})');
    }
    for (final QuestionChoice c in paper.choices) {
      stdout.writeln('choice: ${c.options} choose ${c.choose}');
    }
    for (final Question q in paper.markable) {
      final String t = q.questionText.replaceAll('\n', ' ');
      stdout.writeln('${q.displayNumber.padRight(8)} [${q.sectionId}] ${q.maximumMarks}  ${t.length > 90 ? '${t.substring(0, 90)}…' : t}');
    }
    if (Platform.environment['LOCATE'] == '1') {
      final Map<String, PaperSnap> snaps = await const PaperLocator().locate(path, paper);
      for (final Question q in paper.markable) {
        final PaperSnap? s = snaps[q.questionId];
        stdout.writeln('snap ${q.displayNumber.padRight(6)} ${s == null ? 'NOT FOUND' : 'p${s.pageNumber} y ${s.box.y.toStringAsFixed(3)}–${s.box.bottom.toStringAsFixed(3)}'}');
      }
    }
    for (final String w in paper.warnings) {
      stdout.writeln('warning: $w');
    }
  });
}
