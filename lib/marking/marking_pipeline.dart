import 'dart:io';

import 'package:exam_corrector/ai/model_request.dart';
import 'package:exam_corrector/core/async/cancellation.dart';
import 'package:exam_corrector/core/errors/app_exception.dart';
import 'package:exam_corrector/domain/evidence.dart';
import 'package:exam_corrector/domain/exam_assessment.dart';
import 'package:exam_corrector/domain/exam_document.dart';
import 'package:exam_corrector/domain/json_read.dart';
import 'package:exam_corrector/domain/page_region.dart';
import 'package:exam_corrector/domain/processing_job.dart';
import 'package:exam_corrector/domain/question_paper.dart';
import 'package:exam_corrector/domain/student_answer.dart';
import 'package:exam_corrector/marking/contracts.dart';
import 'package:exam_corrector/marking/document_reader.dart';
import 'package:exam_corrector/marking/exam/answer_key.dart';
import 'package:exam_corrector/marking/exam/question_paper/model_question_paper_extractor.dart';
import 'package:exam_corrector/marking/exam/question_paper/question_paper_parser.dart';
import 'package:exam_corrector/marking/exam/teacher_key/teacher_key.dart';
import 'package:exam_corrector/marking/exam/teacher_key/teacher_key_reader.dart';
import 'package:exam_corrector/marking/marking_settings.dart';
import 'package:exam_corrector/marking/script/answer_cleaner.dart';
import 'package:exam_corrector/marking/script/checks/choice_resolver.dart';
import 'package:exam_corrector/marking/script/checks/mark_checker.dart';
import 'package:exam_corrector/marking/rubric/evidence_check.dart';
import 'package:exam_corrector/marking/rubric/rubric.dart';
import 'package:exam_corrector/marking/rubric/rubric_scorer.dart';
import 'package:exam_corrector/marking/rubric/strictness.dart';
import 'package:exam_corrector/marking/rubric/verdict.dart';
import 'package:exam_corrector/marking/script/marker/key_point_marker.dart';
import 'package:exam_corrector/marking/script/marker/keyed_mcq_marker.dart';
import 'package:exam_corrector/marking/script/matching/label_boundary_detector.dart';
import 'package:exam_corrector/marking/script/matching/paper_question_aligner.dart';
import 'package:exam_corrector/marking/script/matching/teacher_assignments.dart';
import 'package:exam_corrector/marking/script/pages.dart';
import 'package:exam_corrector/marking/script/script_reader.dart';
import 'package:exam_corrector/marking/stage_store.dart';
import 'package:exam_corrector/domain/paper_snaps.dart';
import 'package:exam_corrector/scanning/paper_locator.dart';
import 'package:exam_corrector/models/correction_result.dart';
import 'package:exam_corrector/models/question_result.dart';
import 'package:exam_corrector/services/review/teacher_work_store.dart';

/// The one pipeline: one student's whole answer script, marked.
///
/// ```
/// once per exam   question paper → questions · answer key (AI, or the teacher's)
/// every student   PDF → pages → read (whole pages) → answers matched to
///                 questions → cleaned answers → marked → checked
/// ```
///
/// Every stage saves its result under a key built from its inputs, so an
/// unchanged script is never read twice, a stopped run resumes where it
/// stopped, and a teacher's correction of one reading re-marks only the
/// question it belongs to.
class MarkingPipeline {
  MarkingPipeline({
    required MarkingSettings Function() settings,
    required StageStore store,
    required ModelClient client,
    PageRenderer? renderer,
    DocumentReader documents = const DocumentReader(),
    required ScriptReader Function(MarkingSettings settings) reader,
    QuestionPaperExtractor? questionExtractor,
    AnswerKeyEngine? answerKeys,
    bool writeAnswerKeys = true,
    TeacherKeyReader? teacherKeys,
    MarkingEngine? marker,
    MarkChecker? checker,
    AnswerBoundaryDetector boundaries = const LabelBoundaryDetector(),
    QuestionAligner aligner = const PaperQuestionAligner(),
  })  : _settings = settings,
        _store = store,
        _renderer = renderer ?? PageRenderer(),
        _documents = documents,
        _reader = reader,
        _questionExtractor = questionExtractor ??
            CompositeQuestionPaperExtractor(
              parser: const HeuristicQuestionPaperParser(),
              model: ModelQuestionPaperExtractor(client, settings),
            ),
        _answerKeys = writeAnswerKeys ? answerKeys ?? ModelAnswerKeyEngine(client, settings) : null,
        _teacherKeys = teacherKeys ?? CompositeTeacherKeyReader(model: ModelTeacherKeyReader(client, settings)),
        _marker = marker ?? KeyPointMarker(client, settings),
        _checker = checker ?? MarkChecker(client, settings),
        _boundaries = boundaries,
        _aligner = aligner;

  final MarkingSettings Function() _settings;
  final StageStore _store;
  final PageRenderer _renderer;
  final DocumentReader _documents;
  final ScriptReader Function(MarkingSettings settings) _reader;
  final QuestionPaperExtractor _questionExtractor;
  final AnswerKeyEngine? _answerKeys;

  final TeacherKeyReader _teacherKeys;
  final MarkingEngine _marker;

  /// The second model that checks the marker's marks.
  final MarkChecker _checker;
  final AnswerBoundaryDetector _boundaries;
  final QuestionAligner _aligner;
  final PaperLocator _locator = const PaperLocator();

  StageStore get store => _store;

  /// The version of the matching stage's logic: it is deterministic, so a
  /// saved result is only stale when the code that made it has changed.
  static const String matchingVersion = 'align:v9';

  /// Reads the question paper alone — the same stage, and the same cache, as
  /// a run — so the teacher's answer key can be matched to its questions
  /// before any script is marked.
  Future<QuestionPaper> readQuestionPaper(SelectedDocument paper, {CancellationToken? cancel}) async {
    final _Reporter job = _Reporter(
      ProcessingJob(jobId: 'paper-${paper.contentHash}', stage: ProcessingStage.extractingQuestions),
      null,
    );
    return (await _questions(paper, job, cancel)).paper;
  }

  /// Writes the paper's AI answer key now — once per exam, before any script
  /// is marked — so the teacher can check it first. The same stage and cache
  /// marking uses: a key written here is the key every script is marked
  /// against. Returns the key with the teacher's own key and edits over it.
  Future<({AnswerKey key, QuestionPaper paper, List<String> warnings})> writeAnswerKey(
    SelectedDocument questionPaper, {
    String guidance = '',
    void Function(String message)? onProgress,
    CancellationToken? cancel,
  }) async {
    final _Reporter job = _Reporter(
      ProcessingJob(jobId: 'key-${questionPaper.contentHash}', stage: ProcessingStage.extractingQuestions),
      onProgress == null ? null : (ProcessingJob j) => onProgress(j.message),
    );
    final QuestionPaper paper = (await _questions(questionPaper, job, cancel)).paper;
    final AnswerKey key = await _answerKey(
      paper,
      questionPaper.contentHash,
      guidance: guidance,
      job: job,
      cancel: cancel,
    );
    return (key: key, paper: paper, warnings: job.current.warnings);
  }

  /// The teacher's answer key matched to [paper]'s questions, saved under
  /// the paper: the same key against the same questions is matched once.
  Future<TeacherKey> alignTeacherKey(
    QuestionPaper paper,
    String paperHash,
    TeacherKeySource source, {
    CancellationToken? cancel,
  }) async {
    final String key = 'teacher-key-${StageStore.fingerprint(<Object?>[
          _teacherKeys.fingerprint,
          source.hash,
          paper.toJson(),
          // Was the college's MCQ sections, always empty: kept so keys
          // matched before stay matched.
          const <String>[],
        ])}';
    final TeacherKey? cached = TeacherKey.fromJson(await _store.read(paperHash, key));
    if (cached != null && cached.sourceHash == source.hash) return cached;
    final TeacherKey matched = await _teacherKeys.read(source, paper, cancel: cancel);
    await _store.write(paperHash, key, matched.toJson());
    return matched;
  }

  /// Runs every stage for one answer script against one question paper:
  /// read, map, mark, check.
  ///
  /// Throws a [PipelineException] when a stage before marking fails, a
  /// [CancelledException] when cancelled. A marking failure does not throw:
  /// the assessment comes back with every answer read, no result, and a
  /// failed job saying why — marking again resumes where it stopped.
  ///
  /// [prepareOnly] stops before marking.
  Future<ExamAssessment> run({
    required SelectedDocument answerSheet,
    required SelectedDocument questionPaper,
    String guidance = '',
    Map<String, String> teacherTranscriptions = const <String, String>{},
    Map<String, String> teacherAssignments = const <String, String>{},
    MarkingStrictness strictness = MarkingStrictness.medium,
    void Function(ProcessingJob job)? onUpdate,
    CancellationToken? cancel,
    bool prepareOnly = false,
  }) async {
    final MarkingSettings settings = _settings();
    final _Reporter job =
        _Reporter(ProcessingJob(jobId: jobIdFor(answerSheet, questionPaper), stage: ProcessingStage.uploaded), onUpdate);
    final String hash = answerSheet.contentHash;

    try {
      // 1. The question paper: the structural authority.
      final ({QuestionPaper paper, String key}) questions =
          await _stage(job, ProcessingStage.extractingQuestions, () => _questions(questionPaper, job, cancel));
      job.update(counts: job.counts.copyWith(questions: questions.paper.markable.length));
      job.warn(questions.paper.warnings);
      // Where each question is on the paper, for the snaps the teacher checks
      // answers against. Never stops a run.
      final PaperSnaps? paperSnaps = await _paperSnaps(questionPaper, questions.paper, questions.key, job, cancel);

      // 2. Pages.
      final List<ExamPage> pages = await _stage(job, ProcessingStage.rendering, () => _render(answerSheet, job, cancel));
      job.update(counts: job.counts.copyWith(pagesTotal: pages.length, pagesDone: pages.length));

      // 3. Reading, on the OCR server.
      final ({PageReadout readout, String key}) read =
          await _stage(job, ProcessingStage.readingPages, () => _read(answerSheet, pages, settings, job, cancel));
      job.warn(read.readout.warnings);
      final ExamDocument document = ExamDocument(
        documentId: hash,
        role: DocumentRole.answerSheet,
        filePath: answerSheet.filePath,
        fileName: answerSheet.fileName,
        source: answerSheet.source,
        pages: read.readout.pages,
      );
      job.update(counts: _countRegions(job.counts, document));
      final Map<String, HandwritingEvidence> handwriting =
          _withTeacherReadings(read.readout.handwriting, teacherTranscriptions);

      // 4. Answers mapped to questions.
      final _Matched matched = await _stage(
        job,
        ProcessingStage.aligningQuestions,
        () => _match(
          document,
          handwriting,
          questions.paper,
          teacherTranscriptions,
          teacherAssignments,
          '${read.key}:${questions.key}:${StageStore.fingerprint(teacherTranscriptions)}'
              ':${StageStore.fingerprint(teacherAssignments)}',
        ),
      );
      job.warn(matched.alignment.warnings);

      // 5. Each question's answer, cleaned.
      final EvidenceSet evidence = EvidenceSet(handwriting: matched.handwriting, visuals: read.readout.visuals);
      final Map<String, StudentAnswer> answers = await _stage(
        job,
        ProcessingStage.reconstructingAnswers,
        () async => EvidenceAnswerReconstructor(uncertainBelow: settings.uncertainBelow).reconstruct(
          document: matched.document,
          evidence: evidence,
          alignment: matched.alignment,
          paper: questions.paper,
        ),
      );

      ExamAssessment assessment = ExamAssessment(
        job: job.current,
        answerSheet: matched.document,
        questionPaper: questions.paper,
        evidence: evidence,
        alignment: matched.alignment,
        answers: answers,
        warnings: job.current.warnings,
        paperSnaps: paperSnaps,
      );
      if (prepareOnly) return assessment;

      // 6. Marked against the key, then checked by a second model.
      try {
        final CorrectionResult result = await _stage(
          job,
          ProcessingStage.marking,
          () => _mark(assessment, questionPaper.contentHash, guidance, strictness, settings, job, cancel),
        );
        job.finish(
          result.needsReviewCount > 0 ? ProcessingStage.reviewRequired : ProcessingStage.completed,
          result.needsReviewCount > 0 ? '${result.needsReviewCount} question(s) need your review.' : 'Marked.',
        );
        assessment = assessment.copyWith(job: job.current, result: () => result, warnings: job.current.warnings);
      } on CorrectionException catch (error) {
        job.fail(ProcessingStage.marking, error.message);
        assessment = assessment.copyWith(
          job: job.current,
          warnings: <String>[
            ...job.current.warnings,
            'Marking stopped: ${error.message} Everything read from the script has been kept; '
                'marking again resumes where it stopped.',
          ],
        );
      }

      await _saveJob(hash, questionPaper.contentHash, job.current);
      return assessment;
    } on CancelledException {
      job.finish(ProcessingStage.cancelled, 'Cancelled.');
      await _saveJob(hash, questionPaper.contentHash, job.current);
      rethrow;
    } on AppException catch (error) {
      final ProcessingStage stage = job.current.stage;
      job.fail(stage, error.message);
      await _saveJob(hash, questionPaper.contentHash, job.current);
      if (error is PipelineException) rethrow;
      throw PipelineException(error.message, stage: stage.label);
    }
  }

  static String jobIdFor(SelectedDocument answers, SelectedDocument paper) =>
      '${answers.contentHash}_${paper.contentHash}';

  /// The last saved state of this pair of documents, for resuming.
  Future<ProcessingJob?> lastJob(SelectedDocument answers, SelectedDocument paper) async {
    final JsonMap? saved = await _store.read(answers.contentHash, 'job-${paper.contentHash}');
    return saved == null ? null : ProcessingJob.fromJson(saved);
  }

  Future<void> _saveJob(String hash, String paperHash, ProcessingJob job) async {
    try {
      await _store.write(hash, 'job-$paperHash', job.toJson());
    } on IOException {
      // The job record is a convenience; failing to save it loses nothing.
    }
  }

  // --------------------------------------------------------------------------
  // Stages
  // --------------------------------------------------------------------------

  Future<T> _stage<T>(_Reporter job, ProcessingStage stage, Future<T> Function() body) async {
    job.begin(stage);
    final T result = await body();
    job.complete(stage);
    return result;
  }

  Future<({QuestionPaper paper, String key})> _questions(
    SelectedDocument document,
    _Reporter job,
    CancellationToken? cancel,
  ) async {
    final String key = 'questions-${StageStore.fingerprint(<Object?>[_questionExtractor.fingerprint])}';
    final JsonMap? cached = await _store.read(document.contentHash, key);
    final QuestionPaper? restored = cached == null ? null : QuestionPaper.fromJson(cached);
    // What later stages are keyed on names this paper, not just how it was
    // read: the same script against another paper is matched and marked
    // afresh.
    final String identity = '${document.contentHash}:$key';
    if (restored != null && restored.markable.isNotEmpty) {
      job.reused(ProcessingStage.extractingQuestions);
      return (paper: restored, key: identity);
    }

    String? text;
    List<ExamPage> pages = const <ExamPage>[];
    if (document.source != DocumentSource.scanned && document.source != DocumentSource.image) {
      text = await _documents.textIfPresent(document.filePath);
    }
    if (text == null) pages = await _render(document, job, cancel);

    final QuestionPaper paper = await _questionExtractor.extract(
      QuestionPaperSourceData(document: document, text: text, pages: pages),
      onProgress: job.progress,
      cancel: cancel,
    );
    await _store.write(document.contentHash, key, paper.toJson());
    return (paper: paper, key: identity);
  }

  /// The question paper's pages, rendered, and each question's place on
  /// them. Only for a paper with its own text; null when anything fails.
  Future<PaperSnaps?> _paperSnaps(
    SelectedDocument document,
    QuestionPaper paper,
    String questionsKey,
    _Reporter job,
    CancellationToken? cancel,
  ) async {
    if (document.source == DocumentSource.scanned || document.source == DocumentSource.image) return null;
    final String key = 'paper-snaps-${StageStore.fingerprint(<Object?>[PaperLocator.version, _renderer.fingerprint, questionsKey])}';
    if (await _store.read(document.contentHash, key) case final JsonMap cached) {
      if (PaperSnaps.fromJson(cached) case final PaperSnaps snaps
          when snaps.pages.every((ExamPage p) => p.imagePath == null || File(p.imagePath!).existsSync())) {
        return snaps;
      }
    }
    try {
      final Directory folder =
          await _store.folder(document.contentHash, 'render-${StageStore.fingerprint(_renderer.fingerprint)}');
      final List<ExamPage> pages = await _renderer.render(
        document.filePath,
        documentId: document.contentHash,
        folder: folder,
        cancel: cancel,
      );
      final PaperSnaps snaps = PaperSnaps(
        pages: pages,
        questions: await _locator.locate(document.filePath, paper),
      );
      await _store.write(document.contentHash, key, snaps.toJson());
      return snaps;
    } on CancelledException {
      rethrow;
    } on Object catch (error) {
      job.warn(<String>['The question snaps could not be made: $error']);
      return null;
    }
  }

  Future<List<ExamPage>> _render(SelectedDocument document, _Reporter job, CancellationToken? cancel) async {
    final String key = 'render-${StageStore.fingerprint(_renderer.fingerprint)}';
    // Rendered before, with every page image still there: the PDF need not
    // even be opened.
    final List<ExamPage> cached = readObjects(
      (await _store.read(document.contentHash, key))?['pages'],
      ExamPage.fromJson,
    );
    if (cached.isNotEmpty && cached.every((ExamPage p) => p.imagePath == null || File(p.imagePath!).existsSync())) {
      job.reused(ProcessingStage.rendering);
      return cached;
    }
    final Directory folder = await _store.folder(document.contentHash, key);
    try {
      final List<ExamPage> pages = await _renderer.render(
        document.filePath,
        documentId: document.contentHash,
        folder: folder,
        onPage: (int done, int total) => job.progress('Rendering page $done of $total…', done / total),
        cancel: cancel,
      );
      await _store.write(document.contentHash, key, <String, Object?>{
        'pages': <JsonMap>[for (final ExamPage page in pages) page.toJson()],
      });
      return pages;
    } on PipelineException {
      rethrow;
    } on CancelledException {
      rethrow;
    } on Object catch (error) {
      throw PipelineException('The ${document.role.label} could not be rendered: $error', stage: 'rendering');
    }
  }

  Future<({PageReadout readout, String key})> _read(
    SelectedDocument document,
    List<ExamPage> pages,
    MarkingSettings settings,
    _Reporter job,
    CancellationToken? cancel,
  ) async {
    final ScriptReader reader = _reader(settings);
    final String key = 'read-${StageStore.fingerprint(<Object?>[_renderer.fingerprint, reader.fingerprint])}';
    final PageReadout? cached = switch (await _store.read(document.contentHash, key)) {
      final JsonMap json => PageReadout.fromJson(json),
      null => null,
    };
    if (cached != null && cached.pages.length == pages.length) {
      job.reused(ProcessingStage.readingPages);
      return (readout: cached, key: key);
    }
    final PageReadout readout = await reader.read(
      pages,
      cropFolder: await _store.folder(document.contentHash, 'crops-${StageStore.fingerprint(key)}'),
      onProgress: (String message) => job.progress('$message…', 0.5),
      cancel: cancel,
    );
    // A page that could not be read is not saved as read: the next run asks
    // for the whole script again rather than marking around a gap.
    if (readout.models.length == pages.length) await _store.write(document.contentHash, key, readout.toJson());
    return (readout: readout, key: key);
  }

  /// Applies the teacher's corrected readings over the machine ones.
  Map<String, HandwritingEvidence> _withTeacherReadings(
    Map<String, HandwritingEvidence> evidence,
    Map<String, String> teacher,
  ) {
    if (teacher.isEmpty) return evidence;
    return <String, HandwritingEvidence>{
      for (final MapEntry<String, HandwritingEvidence> e in evidence.entries)
        e.key: teacher.containsKey(e.key) ? e.value.withTeacherText(teacher[e.key]) : e.value,
    };
  }

  Future<_Matched> _match(
    ExamDocument document,
    Map<String, HandwritingEvidence> handwriting,
    QuestionPaper paper,
    Map<String, String> teacherTranscriptions,
    Map<String, String> teacherAssignments,
    String upstream,
  ) async {
    final String key = 'alignment-${StageStore.fingerprint(<Object?>[matchingVersion, upstream])}';
    final JsonMap? cached = await _store.read(document.documentId, key);
    if (cached != null) {
      final ExamDocument? restored = ExamDocument.fromJson(readMap(cached['document']) ?? const <String, Object?>{});
      if (restored != null) {
        return _Matched(
          document: restored,
          handwriting: <String, HandwritingEvidence>{
            ...handwriting,
            for (final HandwritingEvidence e in readObjects(cached['splitEvidence'], HandwritingEvidence.fromJson))
              e.regionId: e,
          },
          alignment: AlignmentResult.fromJson(readMap(cached['alignment']) ?? const <String, Object?>{}),
        );
      }
    }

    BoundaryResult boundaries = _boundaries.detect(document, EvidenceSet(handwriting: handwriting), paper);
    // A block split at a label gets new regions, and the teacher may have
    // corrected one of those: their reading is applied, and the answers found
    // again from it.
    final Map<String, HandwritingEvidence> corrected =
        _withTeacherReadings(boundaries.evidence.handwriting, teacherTranscriptions);
    if (!identical(corrected, boundaries.evidence.handwriting)) {
      boundaries = _boundaries.detect(boundaries.document, EvidenceSet(handwriting: corrected), paper);
    }
    // The teacher's own choices of which writing answers which question come
    // last, over whatever was found.
    final AlignmentResult alignment = const TeacherAssignments().apply(
      _aligner.align(boundaries.segments, paper).withWarnings(boundaries.warnings),
      teacherAssignments,
      boundaries.document,
      paper,
    );
    final ExamDocument cropped = boundaries.document;

    final Map<String, HandwritingEvidence> split = <String, HandwritingEvidence>{
      for (final MapEntry<String, HandwritingEvidence> e in boundaries.evidence.handwriting.entries)
        if (!handwriting.containsKey(e.key)) e.key: e.value,
    };
    await _store.write(document.documentId, key, <String, Object?>{
      'document': cropped.toJson(),
      'splitEvidence': <JsonMap>[for (final HandwritingEvidence e in split.values) e.toJson()],
      'alignment': alignment.toJson(),
    });
    return _Matched(document: cropped, handwriting: boundaries.evidence.handwriting, alignment: alignment);
  }

  Future<CorrectionResult> _mark(
    ExamAssessment assessment,
    String paperHash,
    String guidance,
    MarkingStrictness strictness,
    MarkingSettings settings,
    _Reporter job,
    CancellationToken? cancel,
  ) async {
    final QuestionPaper paper = assessment.questionPaper;
    final AnswerKey key = await _answerKey(paper, paperHash, guidance: guidance, job: job, cancel: cancel);
    final String hash = assessment.answerSheet.documentId;
    final List<MarkingTask> tasks = <MarkingTask>[
      for (final Question question in paper.markable)
        MarkingTask(
          question: question,
          section: paper.section(question.sectionId),
          answer: assessment.answers[question.questionId] ?? StudentAnswer.none(question.questionId),
          markScheme: paper.markSchemeFor(question),
          choice: switch (paper.choicesOf(question.questionId)) {
            [final first, ...] => paper.describeChoice(first.choice),
            _ => '',
          },
          answerKey: paper.markSchemeFor(question).trim().isEmpty ? key.textFor(question.questionId) : '',
          answerKeySource: key.sourceFor(question.questionId) ?? AnswerKeySource.ai,
          keyOption: paper.markSchemeFor(question).trim().isEmpty ? key.optionFor(question.questionId) : null,
          strictness: strictness,
        ),
    ];

    String keyFor(MarkingTask task) => 'mark-${StageStore.fingerprint(<Object?>[
          _marker.fingerprint,
          // Medium, the mode before modes, keeps marks made before them.
          if (task.strictness != MarkingStrictness.medium) task.strictness.name,
          guidance.trim(),
          task.question.toJson(),
          task.markScheme,
          task.choice,
          task.answerKey,
          task.answerKeySource.name,
          task.section?.toJson(),
          task.answer.toJson(),
        ])}';

    // An answer identical to one already marked for this paper — in this
    // script or another — gets the same verdict: the same marks, whoever's
    // script it is and whenever it is marked.
    String sameKey(MarkingTask task) => 'same-${StageStore.fingerprint(<Object?>[
          _marker.fingerprint,
          MarkChecker.version,
          task.strictness.name,
          guidance.trim(),
          task.question.questionId,
          KeyPointMarker.rubricFor(task).version,
          EvidenceCheck.fingerprintText(task.answer.text),
        ])}';

    final Map<String, QuestionResult> results = <String, QuestionResult>{};
    final List<MarkingTask> pending = <MarkingTask>[];
    // A multiple-choice answer the key settles without doubt is marked here:
    // no request, no wait.
    final KeyedMcqMarker keyed = KeyedMcqMarker(reviewThreshold: settings.reviewThreshold);
    for (final MarkingTask task in tasks) {
      if (keyed.mark(task) case final QuestionResult direct) {
        results[task.question.questionId] = direct;
        continue;
      }
      final JsonMap? cached = await _store.read(hash, keyFor(task));
      if (cached != null) {
        if (QuestionResult.fromJson(cached) case final QuestionResult restored) {
          results[task.question.questionId] = restored;
          continue;
        }
      }
      if (!task.answer.isEmpty) {
        if (_fromSame(task, await _store.read(paperHash, sameKey(task)), settings) case final QuestionResult same) {
          results[task.question.questionId] = same;
          await _store.write(hash, keyFor(task), same.toJson());
          continue;
        }
      }
      pending.add(task);
    }
    if (pending.isEmpty) job.reused(ProcessingStage.marking);

    // One script, one marker: a script resumed after an interruption is
    // finished by the model that began it.
    String? judge = judgeOf(results.values);
    for (int index = 0; index < pending.length; index++) {
      cancel?.throwIfCancelled();
      final MarkingTask task = pending[index];
      final QuestionResult marked = (await _marker.mark(
        <MarkingTask>[task],
        guidance: guidance,
        judge: judge,
        onProgress: (String message, double _) => job.progress(message, (results.length + 0.5) / tasks.length),
        cancel: cancel,
      ))
          .single;
      results[task.question.questionId] = marked;
      // An unmarked question is not saved, so the next attempt retries it.
      if (marked.model.isNotEmpty || task.answer.isEmpty) {
        await _store.write(hash, keyFor(task), marked.toJson());
      }
      if (marked.model.isNotEmpty) judge ??= marked.model;
      job.update(counts: job.counts.copyWith(questionsMarked: results.length));
    }

    await _check(
      tasks,
      results,
      guidance: guidance,
      judge: judge,
      settings: settings,
      save: (MarkingTask task, QuestionResult r) async {
        await _store.write(hash, keyFor(task), r.toJson());
        // Checked, so final: what an identical answer elsewhere gets.
        if (r.verdict != null) await _store.write(paperHash, sameKey(task), r.toJson());
      },
      job: job,
      cancel: cancel,
    );

    // Which options of an OR count is decided from the script: the first
    // answered.
    final Map<String, int> firstSeen = <String, int>{
      for (final MapEntry<String, StudentAnswer> entry in assessment.answers.entries)
        if (!entry.value.isEmpty)
          if (_firstPosition(assessment, entry.value) case final int at) entry.key: at,
    };
    final List<QuestionResult> ordered = const ChoiceResolver().resolve(
      paper,
      <QuestionResult>[
        for (final MarkingTask task in tasks)
          results[task.question.questionId]!.copyWith(
            spelling: () => _spellingFor(task, results[task.question.questionId]!),
          ),
      ],
      firstSeen,
    );
    final Set<String> models = <String>{
      for (final QuestionResult q in ordered)
        if (q.model.isNotEmpty && q.model != KeyedMcqMarker.markedBy) q.model,
    };
    return CorrectionResult.fromQuestions(ordered, model: models.join(', '), strictness: strictness.name);
  }

  /// The checker: a second model, from another family, judges the same key
  /// points without seeing the marker's levels, and confirms or rejects the
  /// marker's points outside the key. Where they differ, the marker looks
  /// again once with the checker's reasons; if they still differ, the
  /// marker's levels stand and the teacher is asked to check. The rules then
  /// work out the marks. A checker that cannot be reached leaves the marks as
  /// they are, unchecked, and says so.
  Future<void> _check(
    List<MarkingTask> tasks,
    Map<String, QuestionResult> results, {
    required String guidance,
    required String? judge,
    required MarkingSettings settings,
    required Future<void> Function(MarkingTask task, QuestionResult result) save,
    required _Reporter job,
    CancellationToken? cancel,
  }) async {
    if (!_checker.isSet) return;
    final List<CheckItem> unchecked = <CheckItem>[
      for (final MarkingTask task in tasks)
        if (results[task.question.questionId] case final QuestionResult result
            when result.check == null && !task.answer.isEmpty && result.verdict != null)
          (task: task, result: result),
    ];
    if (unchecked.isEmpty) return;
    Map<String, CheckerView> views = const <String, CheckerView>{};
    try {
      views = await _checker.check(
        unchecked,
        onProgress: (String message, double fraction) => job.progress(message, fraction),
        cancel: cancel,
      );
    } on CorrectionException catch (error) {
      job.warn(<String>['The marks were not checked by a second model this time (${error.message}).']);
      return;
    }
    QuestionResult scored(MarkingTask task, Rubric rubric, QuestionVerdict verdict, String model) =>
        RubricScorer.score(
          task: task,
          rubric: rubric,
          verdict: verdict,
          model: model,
          reviewThreshold: settings.reviewThreshold,
          strictness: task.strictness,
        );
    for (final CheckItem item in unchecked) {
      cancel?.throwIfCancelled();
      final CheckerView? view = views[item.task.question.questionId];
      final QuestionVerdict? first = QuestionVerdict.fromJson(item.result.verdict);
      if (view == null || first == null) continue;
      final Rubric rubric = KeyPointMarker.rubricFor(item.task);
      final QuestionVerdict confirmed = MarkChecker.confirmExtras(first, view);
      final double checkerMarks =
          scored(item.task, rubric, MarkChecker.asChecker(confirmed, view), view.model).awardedMarks;
      final Map<String, String> checkerLevels = <String, String>{
        for (final MapEntry<String, ({PointLevel level, String reason})> e in view.points.entries)
          e.key: e.value.level.name,
      };
      final List<String> disputed = MarkChecker.disputes(rubric, confirmed, view);
      QuestionResult checked;
      if (disputed.isEmpty) {
        checked = scored(item.task, rubric, confirmed, item.result.model).copyWith(
          check: () => MarkCheck(
            outcome: CheckOutcome.agreed,
            checkerMarks: checkerMarks,
            model: view.model,
            checkerLevels: checkerLevels,
          ),
        );
      } else {
        job.progress('Question ${item.task.question.displayNumber}: the checker judged '
            '${disputed.join(', ')} differently — looking again…', 1);
        QuestionVerdict again = confirmed;
        try {
          final QuestionResult remarked = (await _marker.mark(
            <MarkingTask>[item.task.recheck(MarkChecker.recheckNote(rubric, disputed, view))],
            guidance: guidance,
            judge: judge ?? item.result.model,
            cancel: cancel,
          ))
              .single;
          // The levels are looked at again; the points outside the key stay
          // as the checker confirmed them.
          if (QuestionVerdict.fromJson(remarked.verdict) case final QuestionVerdict looked) {
            again = looked.copyWith(extras: confirmed.extras);
          }
        } on CorrectionException catch (error) {
          job.warn(<String>['Question ${item.task.question.displayNumber} could not be looked at again (${error.message}).']);
        }
        final List<String> still = MarkChecker.disputes(rubric, again, view);
        final QuestionResult result = scored(item.task, rubric, again, item.result.model);
        final String why = <String>[
          for (final String id in still)
            if ((again.points[id], view.points[id]) case (final PointVerdict m, final ({PointLevel level, String reason}) c))
              '$id: marker ${m.level.label}, checker ${c.level.label} — ${c.reason}',
        ].join(' · ');
        checked = result.copyWith(
          needsReview: still.isEmpty ? null : true,
          reviewReasons: still.isEmpty
              ? null
              : <String>[
                  ...result.reviewReasons,
                  'Check — the marker and the checker still judge ${still.join(', ')} differently. $why',
                ],
          check: () => MarkCheck(
            outcome: still.isEmpty ? CheckOutcome.remarked : CheckOutcome.disagree,
            checkerMarks: checkerMarks,
            reason: why,
            model: view.model,
            markerFirst: item.result.awardedMarks,
            disputed: disputed,
            checkerLevels: checkerLevels,
          ),
        );
      }
      results[item.task.question.questionId] = checked;
      await save(item.task, checked);
    }
  }

  /// The result an identical answer got, worked out again for [task] — the
  /// same verdict and check, this script's own place on the page. Null when
  /// there is none.
  QuestionResult? _fromSame(MarkingTask task, JsonMap? cached, MarkingSettings settings) {
    final QuestionResult? same = cached == null ? null : QuestionResult.fromJson(cached);
    final QuestionVerdict? verdict = QuestionVerdict.fromJson(same?.verdict);
    if (same == null || verdict == null || same.check == null) return null;
    final QuestionResult result = RubricScorer.score(
      task: task,
      rubric: KeyPointMarker.rubricFor(task),
      verdict: verdict,
      model: same.model,
      reviewThreshold: settings.reviewThreshold,
      strictness: task.strictness,
    );
    final List<String> disputed = <String>[
      for (final String reason in same.reviewReasons)
        if (reason.startsWith('Check —')) reason,
    ];
    return result.copyWith(
      needsReview: disputed.isEmpty ? null : true,
      reviewReasons: <String>[...result.reviewReasons, ...disputed],
      check: () => same.check,
    );
  }

  /// The spelling deduction to suggest for [task]'s answer: from the words
  /// the reader flagged as possibly misspelt. Suggested only — the teacher
  /// confirms it.
  static SpellingSuggestion? _spellingFor(MarkingTask task, QuestionResult result) {
    if (task.answer.isEmpty || result.model == KeyedMcqMarker.markedBy) return null;
    final List<String> words = <String>[
      for (final TextEvidenceItem item in task.answer.textEvidence)
        if (item.source == ReadingSource.ocrServer && !item.possiblyStruck)
          for (final UncertainSpan span in item.uncertainSpans)
            if (span.text.trim().isNotEmpty) span.text.trim(),
    ];
    final ({int some, int half, int all})? steps = task.strictness.spellingSteps;
    if (steps == null) return null;
    return SpellingSuggestion.suggest(words, result.maximumMarks, half: steps.half, all: steps.all);
  }

  /// The model that marked [results]: the most frequent one, should an older
  /// run have mixed them. Null before anything was marked by a model.
  static String? judgeOf(Iterable<QuestionResult> results) {
    final Map<String, int> counts = <String, int>{};
    for (final QuestionResult result in results) {
      // Settled by the teacher's key, not by a model.
      if (result.model.isEmpty || result.model == KeyedMcqMarker.markedBy) continue;
      counts[result.model] = (counts[result.model] ?? 0) + 1;
    }
    if (counts.isEmpty) return null;
    return counts.entries.reduce((MapEntry<String, int> a, MapEntry<String, int> b) => b.value > a.value ? b : a).key;
  }

  /// The paper's answer key: prepared once from the questions alone — never
  /// from an answer — and shared by every script of the paper, with the
  /// teacher's corrections over it. A key that cannot be prepared is not
  /// fatal: the paper is marked without one, and the teacher told.
  Future<AnswerKey> _answerKey(
    QuestionPaper paper,
    String paperHash, {
    required String guidance,
    required _Reporter job,
    CancellationToken? cancel,
  }) async {
    final TeacherWorkStore work = TeacherWorkStore(_store);
    final Map<String, String> edits = await work.answerKeyEdits(paperHash);
    final Map<String, TeacherKeyEntry> own = await _teacherKeyFor(paper, paperHash, work, job, cancel);
    final AnswerKeyEngine? engine = _answerKeys;
    final List<AnswerKeyTask> tasks = _keyTasks(paper, own);
    if (engine == null || tasks.isEmpty) return AnswerKey(teacher: own, edits: edits);

    final String cacheKey = 'answer-key-${StageStore.fingerprint(<Object?>[
          engine.fingerprint,
          guidance.trim(),
          // Were the syllabus course and the marking standard, both always
          // empty here: kept so a key written before stays the key.
          '',
          '',
          for (final AnswerKeyTask task in tasks) <Object?>[task.question.toJson(), '', task.choice],
        ])}';
    final JsonMap? cached = await _store.read(paperHash, cacheKey);
    Map<String, AnswerKeyEntry> entries = AnswerKey.entriesFromJson(cached);
    if (cached == null) {
      try {
        entries = await engine.prepare(
          tasks,
          guidance: guidance,
          onProgress: (String message, double fraction) => job.progress(message, 0),
          cancel: cancel,
        );
        if (entries.isNotEmpty) await _store.write(paperHash, cacheKey, AnswerKey(entries: entries).toJson());
      } on CorrectionException catch (error) {
        job.warn(<String>[
          'The answer key could not be prepared (${error.message}); questions without a printed mark scheme '
              'were marked without one.',
        ]);
        return AnswerKey(teacher: own, edits: edits);
      }
    }
    final AnswerKey key = AnswerKey(entries: entries, teacher: own, edits: edits);
    try {
      await work.saveAnswerKey(paperHash, key.toJson());
    } on IOException {
      // Only the teacher's view of the key; marking has what it needs.
    }
    return key;
  }

  /// The questions the AI writes a key for: those nothing else covers — not
  /// the printed scheme, and not the teacher's own key.
  static List<AnswerKeyTask> _keyTasks(
    QuestionPaper paper,
    Map<String, TeacherKeyEntry> own,
  ) =>
      <AnswerKeyTask>[
        for (final Question question in paper.markable)
          if (paper.markSchemeFor(question).trim().isEmpty &&
              (question.maximumMarks ?? 0) > 0 &&
              !own.containsKey(question.questionId))
            AnswerKeyTask(
              question: question,
              section: paper.section(question.sectionId),
              choice: switch (paper.choicesOf(question.questionId)) {
                [final first, ...] => paper.describeChoice(first.choice),
                _ => '',
              },
            ),
      ];

  /// The teacher's own key, for the questions it may cover: those the paper
  /// prints no scheme for. A key saved before the paper could be read is
  /// matched now, and saved matched.
  Future<Map<String, TeacherKeyEntry>> _teacherKeyFor(
    QuestionPaper paper,
    String paperHash,
    TeacherWorkStore work,
    _Reporter job,
    CancellationToken? cancel,
  ) async {
    TeacherKey? key;
    try {
      key = TeacherKey.fromJson(await work.teacherKey(paperHash));
    } on IOException {
      return const <String, TeacherKeyEntry>{};
    }
    if (key == null) return const <String, TeacherKeyEntry>{};
    if (!key.matched) {
      try {
        job.progress('Matching your answer key to the questions…', 0);
        key = await alignTeacherKey(
          paper,
          paperHash,
          TeacherKeySource(fileName: key.fileName, hash: key.sourceHash, text: key.text),
          cancel: cancel,
        );
        await work.saveTeacherKey(paperHash, key.toJson());
      } on CorrectionException catch (error) {
        job.warn(<String>[
          'Your answer key could not be matched to the questions (${error.message}); the paper was marked without it.',
        ]);
        return const <String, TeacherKeyEntry>{};
      }
    }
    return <String, TeacherKeyEntry>{
      for (final Question question in paper.markable)
        if (key.entries[question.questionId] case final TeacherKeyEntry entry
            when !entry.isEmpty && paper.markSchemeFor(question).trim().isEmpty)
          question.questionId: entry,
    };
  }

  /// Where an answer begins on the script, as a sortable number.
  static int? _firstPosition(ExamAssessment assessment, StudentAnswer answer) {
    int? first;
    for (final String id in answer.regionIds) {
      final PageRegion? region = assessment.region(id);
      if (region == null) continue;
      final int at = region.pageNumber * 100000 + region.readingOrder;
      if (first == null || at < first) first = at;
    }
    return first;
  }

  ProcessingCounts _countRegions(ProcessingCounts counts, ExamDocument document) {
    int of(RegionType type) => document.countOf(type);
    return counts.copyWith(
      answerRegions: document.regions.where((PageRegion r) => r.type.isAnswerContent).length,
      handwritingRegions:
          document.regions.where((PageRegion r) => r.type.isTextual && r.type.isAnswerContent).length,
      diagrams: of(RegionType.diagram),
      graphs: of(RegionType.graph),
      tables: of(RegionType.table),
      equations: of(RegionType.equation),
      crossedOut: of(RegionType.crossedOut),
    );
  }
}

class _Matched {
  const _Matched({required this.document, required this.handwriting, required this.alignment});

  final ExamDocument document;
  final Map<String, HandwritingEvidence> handwriting;
  final AlignmentResult alignment;
}

/// Tracks the job and tells the listener about every change.
class _Reporter {
  _Reporter(this.current, this._listener);

  ProcessingJob current;
  final void Function(ProcessingJob job)? _listener;

  ProcessingCounts get counts => current.counts;

  /// The whole run, stamped on every change so the job saved at any point
  /// says how long the run had taken.
  final Stopwatch _run = Stopwatch()..start();

  void _emit(ProcessingJob job) {
    current = job.copyWith(elapsed: _run.elapsed);
    _listener?.call(current);
  }

  final Map<ProcessingStage, Stopwatch> _clocks = <ProcessingStage, Stopwatch>{};

  void begin(ProcessingStage stage) {
    _clocks[stage] = Stopwatch()..start();
    _emit(current.copyWith(stage: stage, stageFraction: 0, message: '${stage.label}…'));
  }

  void progress(String message, double fraction) => _emit(current.copyWith(message: message, stageFraction: fraction));

  void complete(ProcessingStage stage) => _emit(
        current.copyWith(
          completedStages: <ProcessingStage>{...current.completedStages, stage},
          stageFraction: 1,
          durations: <ProcessingStage, Duration>{
            ...current.durations,
            if (_clocks.remove(stage) case final Stopwatch clock) stage: clock.elapsed,
          },
        ),
      );

  void reused(ProcessingStage stage) => _emit(
        current.copyWith(
          reusedStages: <ProcessingStage>{...current.reusedStages, stage},
          message: '${stage.label} — reused from the last run.',
        ),
      );

  void update({ProcessingCounts? counts}) => _emit(current.copyWith(counts: counts));

  void warn(List<String> warnings) {
    if (warnings.isEmpty) return;
    _emit(current.copyWith(
      warnings: <String>[
        ...current.warnings,
        for (final String w in warnings)
          if (!current.warnings.contains(w)) w,
      ],
    ));
  }

  void finish(ProcessingStage stage, String message) => _emit(current.copyWith(stage: stage, message: message));

  void fail(ProcessingStage stage, String message) => _emit(
        current.copyWith(
          stage: ProcessingStage.failed,
          failedStage: () => stage,
          error: () => message,
          message: message,
        ),
      );
}
