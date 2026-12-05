// Maps saved OCR-server page results (no server, no AI) against a question
// paper with the app's own rules, and prints where each answer went.
//
//   SCAN_RESULTS=ocr_server/eval/scan-2026-12-04/result flutter test tool/mapping_check.dart
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:exam_corrector/app/app_theme.dart';
import 'package:exam_corrector/domain/exam_assessment.dart';
import 'package:exam_corrector/domain/processing_job.dart';
import 'package:exam_corrector/features/marking_run/marking_run.dart';
import 'package:exam_corrector/features/results/ui/mapping_view.dart';
import 'package:exam_corrector/features/results/ui/page_snap.dart';
import 'package:exam_corrector/domain/paper_snaps.dart';
import 'package:exam_corrector/marking/script/pages.dart';
import 'package:exam_corrector/scanning/paper_locator.dart';

import 'package:exam_corrector/domain/evidence.dart';
import 'package:exam_corrector/domain/exam_document.dart';
import 'package:exam_corrector/domain/json_read.dart';
import 'package:exam_corrector/domain/page_region.dart';
import 'package:exam_corrector/domain/question_paper.dart';
import 'package:exam_corrector/domain/student_answer.dart';
import 'package:exam_corrector/marking/contracts.dart';
import 'package:exam_corrector/marking/document_reader.dart';
import 'package:exam_corrector/marking/exam/question_paper/table_paper_parser.dart';
import 'package:exam_corrector/marking/script/answer_cleaner.dart';
import 'package:exam_corrector/marking/script/matching/label_boundary_detector.dart';
import 'package:exam_corrector/marking/script/matching/paper_question_aligner.dart';
import 'package:exam_corrector/scanning/scan_mapper.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('mapping of saved scan results', (WidgetTester tester) async {
    final String results = Platform.environment['SCAN_RESULTS'] ?? 'ocr_server/eval/scan-2026-12-04/result';
    final String paperPath = Platform.environment['EXAM_CORRECTOR_PDF'] ?? 'user_inputs/qus/IoT Question Paper-3.pdf';
    final String? text = await tester.runAsync<String?>(() => const DocumentReader().textIfPresent(paperPath));
    final QuestionPaper paper = const TablePaperParser().parse(text!, documentId: 'paper')!;

    final List<ExamPage> pages = <ExamPage>[];
    final Map<String, HandwritingEvidence> handwriting = <String, HandwritingEvidence>{};
    final Map<String, VisualEvidence> visuals = <String, VisualEvidence>{};
    final List<File> files = Directory(results)
        .listSync()
        .whereType<File>()
        .where((File f) => RegExp(r'page-\d+\.json$').hasMatch(f.path))
        .toList()
      ..sort((File a, File b) => a.path.compareTo(b.path));
    for (final File file in files) {
      final int number = int.parse(RegExp(r'page-(\d+)').firstMatch(file.path)!.group(1)!);
      final String image = '${File(results).parent.path}/pages/page-${number.toString().padLeft(2, '0')}.jpg';
      final ExamPage page = ExamPage(
        pageId: ExamPage.idFor('script', number),
        pageNumber: number,
        width: 1653,
        height: 2339,
        imagePath: File(image).existsSync() ? image : null,
      );
      final ScannedPage scanned = ScanMapper.page(readMap(jsonDecode(file.readAsStringSync()))!, page);
      pages.add(page.copyWith(regions: scanned.regions, isBlank: scanned.blank));
      handwriting.addAll(scanned.handwriting);
      visuals.addAll(scanned.visuals);
    }
    final ExamDocument document = ExamDocument(
      documentId: 'script',
      role: DocumentRole.answerSheet,
      filePath: '',
      fileName: 'script',
      source: DocumentSource.scanned,
      pages: pages,
    );
    final EvidenceSet evidence = EvidenceSet(handwriting: handwriting, visuals: visuals);
    final BoundaryResult boundaries = const LabelBoundaryDetector().detect(document, evidence, paper);
    final AlignmentResult alignment =
        const PaperQuestionAligner().align(boundaries.segments, paper).withWarnings(boundaries.warnings);
    final Map<String, StudentAnswer> answers = const EvidenceAnswerReconstructor(uncertainBelow: 0.8).reconstruct(
      document: boundaries.document,
      evidence: boundaries.evidence,
      alignment: alignment,
      paper: paper,
    );

    for (final Question q in paper.markable) {
      final QuestionAlignment? a = alignment.alignments[q.questionId];
      final StudentAnswer? answer = answers[q.questionId];
      if (a == null || answer == null || answer.isEmpty) {
        stdout.writeln('${q.displayNumber.padRight(6)} —');
        continue;
      }
      final String text = answer.text.replaceAll('\n', ' | ');
      stdout.writeln('${q.displayNumber.padRight(6)} p${answer.pages.join(',')}  '
          '${(a.confidence * 100).round()}% ${a.methods.map((AlignmentMethod m) => m.name).join('+')}  '
          '${text.length > 110 ? '${text.substring(0, 110)}…' : text}');
    }
    final Map<String, PageRegion> regions = <String, PageRegion>{
      for (final ExamPage p in boundaries.document.pages)
        for (final PageRegion r in p.regions) r.regionId: r,
    };
    for (final String id in alignment.unassignedRegionIds) {
      stdout.writeln('NOT PLACED p${regions[id]?.pageNumber}: ${boundaries.evidence.handwriting[id]?.effectiveText ?? regions[id]?.detectedText}');
    }
    for (final String id in alignment.preambleRegionIds) {
      stdout.writeln('PREAMBLE p${regions[id]?.pageNumber}: ${boundaries.evidence.handwriting[id]?.effectiveText ?? regions[id]?.detectedText}');
    }
    for (final String w in alignment.warnings) {
      stdout.writeln('warning: $w');
    }

    // Where each question is on the paper, with its pages rendered.
    final Directory rendered = Directory.systemTemp.createTempSync('paper');
    final PaperSnaps? snaps = await tester.runAsync<PaperSnaps>(() async => PaperSnaps(
          pages: await PageRenderer().render(paperPath, documentId: 'paper', folder: rendered),
          questions: await const PaperLocator().locate(paperPath, paper),
        ));
    stdout.writeln('question snaps: ${snaps?.questions.length} of ${paper.markable.length}');

    // The mapping view, drawn with this result at a laptop's size.
    final ExamAssessment assessment = ExamAssessment(
      job: const ProcessingJob(jobId: 'check', stage: ProcessingStage.completed),
      answerSheet: boundaries.document,
      questionPaper: paper,
      evidence: boundaries.evidence,
      alignment: alignment,
      answers: answers,
      warnings: alignment.warnings,
      paperSnaps: snaps,
    );
    stdout.writeln('summary: ${MarkingRunFeature.mappedSummary(assessment)}');
    tester.view.physicalSize = const Size(1100, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light,
      home: Scaffold(body: MappingView(assessment: assessment, summary: MarkingRunFeature.mappedSummary(assessment))),
    ));
    await tester.pumpAndSettle();
    for (int i = 0; i < 40; i++) {
      await tester.drag(find.byType(ListView), const Offset(0, -600));
      await tester.pump();
    }
    expect(tester.takeException(), isNull);
    // Snaps stay closed until a question's toggle opens them.
    await tester.drag(find.byType(ListView), const Offset(0, 100000));
    await tester.pumpAndSettle();
    expect(find.byType(PageSnap, skipOffstage: false), findsNothing);
    // A question opens in place; its snaps open from there.
    await tester.tap(find.byKey(const ValueKey<String>('question-row-Q1')));
    await tester.pumpAndSettle();
    final Finder toggle = find.byKey(const Key('snaps-toggle-Q1'));
    expect(toggle, findsOneWidget);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(find.byType(PageSnap), findsNWidgets(2), reason: 'the question, and its answer on page 1');
    expect(tester.takeException(), isNull);

    // The mapped answers as text (DUMP_ANSWERS=<file>), for a marking test.
    if (Platform.environment['DUMP_ANSWERS'] case final String out when out.isNotEmpty) {
      File(out).writeAsStringSync(const JsonEncoder.withIndent(' ').convert(<String, Object?>{
        for (final Question q in paper.markable)
          q.questionId: <String, Object?>{
            'label': q.displayNumber,
            'question': q.questionText,
            'marks': q.maximumMarks,
            'answer': answers[q.questionId]?.text ?? '',
          },
      }));
    }

    // Each answer's area on each page (what its snaps show), for checking.
    for (final Question q in paper.markable) {
      final StudentAnswer? answer = answers[q.questionId];
      if (answer == null || answer.isEmpty) continue;
      final Map<int, List<double>> span = <int, List<double>>{};
      for (final String id in <String>{...answer.regionIds, ...answer.visualRegionIds}) {
        final PageRegion? r = regions[id];
        if (r == null) continue;
        final List<double> s = span.putIfAbsent(r.pageNumber, () => <double>[1, 0]);
        if (r.box.y < s[0]) s[0] = r.box.y;
        if (r.box.bottom > s[1]) s[1] = r.box.bottom;
      }
      stdout.writeln('area ${q.questionId} ${span.entries.map((MapEntry<int, List<double>> e) => '${e.key}:${e.value[0].toStringAsFixed(3)}:${e.value[1].toStringAsFixed(3)}').join(' ')}');
    }
    stdout.writeln('mapping view drawn without errors');
  });
}
