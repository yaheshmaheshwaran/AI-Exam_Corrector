// Marks script A with the real pipeline and the real models — Groq's
// gpt-oss-120b marks, Qwen3.8 checks — against the answer key the teacher
// approved in the app, and prints each question's mark, the checker's verdict
// and how long it took.
//
//   flutter test tool/mark_check.dart
//
// The pages come from the saved OCR-server results (no Kaggle time), the
// question paper and the approved key from the app's cache, and the Groq key
// from the app's settings. Nothing is saved to the app's cache: the run uses
// a temporary one.
//
//   SCAN=<folder with pages/ and result/>   default ocr_server/eval/scan-2026-12-04
//   OUT=<file>                               where to write the marks as JSON
//   STRICTNESS=easy|medium|hard              the marking mode (default medium)
//
// The examiner's marks are not read here and never sent to any model: the
// comparison with them is done afterwards, from the JSON this writes.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:exam_corrector/ai/ai_settings.dart';
import 'package:exam_corrector/ai/llm_client.dart';
import 'package:exam_corrector/ai/usage.dart';
import 'package:exam_corrector/core/async/cancellation.dart';
import 'package:exam_corrector/core/utils/marks_format.dart';
import 'package:exam_corrector/domain/evidence.dart';
import 'package:exam_corrector/domain/exam_assessment.dart';
import 'package:exam_corrector/domain/exam_document.dart';
import 'package:exam_corrector/domain/json_read.dart';
import 'package:exam_corrector/domain/processing_job.dart';
import 'package:exam_corrector/domain/question_paper.dart';
import 'package:exam_corrector/marking/contracts.dart';
import 'package:exam_corrector/marking/exam/answer_key.dart';
import 'package:exam_corrector/marking/marking_pipeline.dart';
import 'package:exam_corrector/marking/marking_settings.dart';
import 'package:exam_corrector/marking/rubric/strictness.dart';
import 'package:exam_corrector/marking/script/pages.dart';
import 'package:exam_corrector/marking/script/script_reader.dart';
import 'package:exam_corrector/marking/stage_store.dart';
import 'package:exam_corrector/models/correction_result.dart';
import 'package:exam_corrector/models/question_result.dart';
import 'package:exam_corrector/scanning/scan_mapper.dart';
import 'package:exam_corrector/services/settings_store.dart';

const String _paperHash = '6f53cd2db1fc9e180767d382';

void main() {
  test('script A, marked and checked by the real models', () async {
    final String scan = Platform.environment['SCAN'] ?? 'ocr_server/eval/scan-2026-12-04';
    final Directory cache = Directory('${SettingsStore.supportDirectory()!.path}/cache/docs/$_paperHash');

    // The question paper as the app last read it, and the key the teacher
    // approved for it.
    final File questions = (cache
            .listSync()
            .whereType<File>()
            .where((File f) => f.path.split('/').last.startsWith('questions-'))
            .toList()
          ..sort((File a, File b) => b.lastModifiedSync().compareTo(a.lastModifiedSync())))
        .first;
    final QuestionPaper paper = QuestionPaper.fromJson(readMap(jsonDecode(questions.readAsStringSync()))!)!;
    final Map<String, AnswerKeyEntry> approved =
        AnswerKey.entriesFromJson(readMap(jsonDecode(File('${cache.path}/answer-key-latest.json').readAsStringSync())));

    final Directory temp = Directory.systemTemp.createTempSync('mark-check');
    final StageStore store = StageStore(temp);
    final Directory paperDocs = Directory('${temp.path}/docs/$_paperHash')..createSync(recursive: true);
    for (final String name in <String>['answer-key-edits.json', 'teacher-key.json']) {
      final File file = File('${cache.path}/$name');
      if (file.existsSync()) file.copySync('${paperDocs.path}/$name');
    }

    final AiSettings ai = await AiSettings.load();
    final MarkingSettings settings = MarkingSettings(ai: ai);
    final UsageMonitor usage = UsageMonitor();
    final LlmClient client = LlmClient(() => ai, usage: usage);
    final MarkingPipeline pipeline = MarkingPipeline(
      settings: () => settings,
      store: store,
      client: client,
      renderer: _SavedPages('$scan/pages'),
      reader: (_) => _SavedReadings('$scan/result'),
      questionExtractor: _Known(paper),
      answerKeys: _Approved(approved),
    );

    SelectedDocument doc(String name, DocumentRole role, String hash, DocumentSource source) => SelectedDocument(
          role: role,
          filePath: '/$name',
          fileName: name,
          contentHash: hash,
          byteCount: 1,
          pageCount: 14,
          source: source,
        );

    final Stopwatch clock = Stopwatch()..start();
    String lastStage = '';
    final ExamAssessment assessment = await pipeline.run(
      answerSheet: doc('scriptA.pdf', DocumentRole.answerSheet, 'scriptA-check', DocumentSource.scanned),
      questionPaper: doc('paper.pdf', DocumentRole.questionPaper, _paperHash, DocumentSource.image),
      strictness: MarkingStrictness.fromWire(Platform.environment['STRICTNESS'] ?? 'medium'),
      onUpdate: (ProcessingJob job) {
        if (job.message != lastStage) {
          lastStage = job.message;
          stdout.writeln('[${clock.elapsed.inSeconds}s] ${job.message}');
        }
      },
    );
    final double seconds = clock.elapsedMilliseconds / 1000;

    stdout.writeln('');
    for (final String warning in assessment.warnings) {
      stdout.writeln('warning: $warning');
    }
    final CorrectionResult? result = assessment.result;
    if (result == null) {
      stdout.writeln('NOT MARKED: ${assessment.job.error}');
      return;
    }
    stdout.writeln('${'Q'.padRight(6)} ${'mark'.padLeft(9)}  ${'by'.padRight(14)} checker');
    for (final QuestionResult q in result.questions) {
      final MarkCheck? check = q.check;
      stdout.writeln('${q.questionNumber.padRight(6)} '
          '${'${formatMarks(q.awardedMarks)}/${formatMarks(q.maximumMarks)}'.padLeft(9)}  '
          '${(q.model.split('/').last).padRight(14)} '
          '${check == null ? '' : '${check.outcome.name} (${formatMarks(check.checkerMarks)})'}'
          '${q.counted ? '' : '  not counted'}'
          '${q.spelling == null ? '' : '  spelling −${formatMarks(q.spelling!.deduction)} suggested'}');
    }
    stdout.writeln('\nTotal (${result.strictness}) ${formatMarks(result.totalMarks)} / ${formatMarks(result.maximumTotalMarks)} '
        'in ${seconds.toStringAsFixed(0)} s');
    for (final MapEntry<String, DayUsage> day in usage.today.entries) {
      stdout.writeln('${day.key}: ${day.value.requests} requests');
    }

    final String out = Platform.environment['OUT'] ?? '${temp.path}/marks.json';
    File(out).writeAsStringSync(const JsonEncoder.withIndent(' ').convert(<String, Object?>{
      'seconds': seconds,
      'strictness': result.strictness,
      'total': result.totalMarks,
      'maximum': result.maximumTotalMarks,
      'questions': <JsonMap>[
        for (final QuestionResult q in result.questions)
          <String, Object?>{
            'question': q.questionNumber,
            'id': q.questionId,
            'marks': q.awardedMarks,
            'maximum': q.maximumMarks,
            'counted': q.counted,
            'model': q.model,
            'check': q.check?.toJson(),
            'points': <JsonMap>[for (final MarkingPoint p in q.markingPoints) p.toJson()],
            'feedback': q.evaluation,
          },
      ],
    }));
    stdout.writeln('written to $out');
  }, timeout: const Timeout(Duration(minutes: 30)));
}

/// The pages saved from the scan, without PDFium.
class _SavedPages extends PageRenderer {
  _SavedPages(this.folder);

  final String folder;

  @override
  Future<List<ExamPage>> render(
    String pdfPath, {
    required String documentId,
    required Directory folder,
    void Function(int done, int total)? onPage,
    CancellationToken? cancel,
  }) async {
    final List<File> files = Directory(this.folder).listSync().whereType<File>().toList()
      ..sort((File a, File b) => a.path.compareTo(b.path));
    return <ExamPage>[
      for (int i = 0; i < files.length; i++)
        ExamPage(
          pageId: ExamPage.idFor(documentId, i + 1),
          pageNumber: i + 1,
          width: 1653,
          height: 2339,
          imagePath: files[i].path,
        ),
    ];
  }
}

/// The OCR server's saved page results, read as the app reads them.
class _SavedReadings implements ScriptReader {
  _SavedReadings(this.folder);

  final String folder;

  @override
  String get fingerprint => 'saved:$folder';

  @override
  Future<PageReadout> read(
    List<ExamPage> pages, {
    required Directory cropFolder,
    void Function(String message)? onProgress,
    CancellationToken? cancel,
  }) async {
    final List<ExamPage> read = <ExamPage>[];
    final Map<String, HandwritingEvidence> handwriting = <String, HandwritingEvidence>{};
    final Map<String, VisualEvidence> visuals = <String, VisualEvidence>{};
    for (final ExamPage page in pages) {
      final File file = File('$folder/page-${page.pageNumber.toString().padLeft(2, '0')}.json');
      final ScannedPage scanned = ScanMapper.page(readMap(jsonDecode(file.readAsStringSync()))!, page);
      read.add(page.copyWith(regions: scanned.regions, isBlank: scanned.blank));
      handwriting.addAll(scanned.handwriting);
      visuals.addAll(scanned.visuals);
    }
    return PageReadout(
      pages: read,
      handwriting: handwriting,
      visuals: visuals,
      models: <int, String>{for (final ExamPage p in pages) p.pageNumber: 'saved'},
    );
  }
}

/// The question paper as the app read it.
class _Known implements QuestionPaperExtractor {
  const _Known(this.paper);

  final QuestionPaper paper;

  @override
  String get fingerprint => 'known';

  @override
  Future<QuestionPaper> extract(QuestionPaperSourceData source,
          {StageProgress? onProgress, CancellationToken? cancel}) async =>
      paper;
}

/// The key the teacher approved, as it was written.
class _Approved implements AnswerKeyEngine {
  const _Approved(this.entries);

  final Map<String, AnswerKeyEntry> entries;

  @override
  String get fingerprint => 'approved';

  @override
  Future<Map<String, AnswerKeyEntry>> prepare(
    List<AnswerKeyTask> tasks, {
    required String guidance,
    StageProgress? onProgress,
    CancellationToken? cancel,
  }) async =>
      entries;
}
