import 'dart:async';

import 'package:exam_corrector/ai/model_roles.dart';
import 'package:exam_corrector/ai/providers.dart';
import 'package:exam_corrector/ai/usage.dart';
import 'package:exam_corrector/core/async/cancellation.dart';
import 'package:exam_corrector/core/errors/app_exception.dart';
import 'package:exam_corrector/core/utils/duration_format.dart';
import 'package:exam_corrector/core/utils/marks_format.dart';
import 'package:exam_corrector/domain/exam_assessment.dart';
import 'package:exam_corrector/domain/exam_document.dart';
import 'package:exam_corrector/domain/processing_job.dart';
import 'package:exam_corrector/domain/student_answer.dart';
import 'package:exam_corrector/models/correction_result.dart';
import 'package:exam_corrector/state/marked_script.dart';
import 'package:exam_corrector/features/workspace.dart';

/// The run: one press scans the script, maps its answers, marks them against
/// the key and has the checker check the marks.
mixin MarkingRunFeature on Workspace {
  DateTime? runStart;
  ({Duration took, int scripts})? previousRun;

  /// When the run under way began; null when nothing is running.
  DateTime? get runStartedAt => runStart;

  /// How long the last run took; null before the first.
  ({Duration took, int scripts})? get lastRun => previousRun;

  /// How long the run under way has taken so far; zero between runs.
  Duration get runTime => runStart == null ? Duration.zero : clockNow().difference(runStart!);

  /// Scans, maps, marks and checks the script. Every finished page and mark
  /// is kept, so starting again continues where a stopped run left off — and
  /// a teacher's correction of one reading re-marks only that question.
  @override
  Future<void> startCorrection() async {
    if (isBusy) return;
    final MarkedScript? script = currentScript;
    if (!readyToMark(script)) return;

    final CancellationToken token = CancellationToken();
    runToken = token;
    runStart = clockNow();
    resumable = null;
    setStatus('Starting…');
    bool done = false;
    try {
      final ExamAssessment? assessment = await runScript(script!, token);
      if (assessment == null) return;
      done = true;
      final CorrectionResult? result = assessment.result;
      if (result == null) {
        final DateTime? back = markingBackAt;
        fail(
          back == null
              ? 'Scanned, but marking stopped — everything read was kept.'
              : 'Scanned. Marking waits for the allowance until ${clockText(back)}.',
          back == null
              ? '${assessment.job.error ?? 'Marking failed.'} Press Scan & mark again to continue marking.'
              : "Everything on the paper has been read and kept. Groq's free allowance for the marker is "
                  'used up until ${clockText(back)}; press Scan & mark again then.',
        );
      } else {
        setStatus('${summarise(result)} Took ${formatElapsed(runTime)}.');
      }
    } on CancelledException {
      setStatus('Stopped after ${formatElapsed(runTime)}. Pages and marks already done are kept; '
          'Scan & mark again continues.');
    } finally {
      previousRun = (took: runTime, scripts: done ? 1 : 0);
      runStart = null;
      runToken = null;
      notifyListeners();
    }
  }

  /// What the teacher is told when no marking model has a key.
  static const String markerNotReadyMessage =
      'Add the Groq API key in Settings → Models to mark — it is free at console.groq.com.';

  /// "Mapped answers to 18 of 26 questions; 2 unsure; 1 piece of writing not
  /// placed."
  static String mappedSummary(ExamAssessment assessment) {
    final int questions = assessment.questionPaper.markable.length;
    final int answered = assessment.alignment.alignments.length;
    final int unsure = assessment.alignment.alignments.values
        .where((QuestionAlignment a) => a.confidence < unsureBelow)
        .length;
    final int loose = assessment.alignment.unassignedRegionIds.length;
    final String parts = <String>[
      'Mapped answers to $answered of $questions questions',
      if (unsure > 0) '$unsure unsure',
      if (loose > 0) '$loose piece${loose == 1 ? '' : 's'} of writing not placed',
    ].join('; ');
    return '$parts.';
  }

  /// A mapping less sure than this is shown for the teacher to check.
  static const double unsureBelow = 0.8;

  /// Which model marks, in the teacher's words.
  String get engineLabel {
    final List<String> markers = markersInUse;
    if (markers.isEmpty) return '';
    final ModelProvider? provider = aiSettings.providers.of(markers.first);
    return provider?.label ?? markers.first;
  }

  /// Checks what a run needs, raising the reason when something is missing.
  bool readyToMark(MarkedScript? script) {
    final SelectedDocument? paper = chosenPaper;
    if (script == null) {
      raiseError("Choose the student's answer sheet first.");
      return false;
    }
    if (paper == null) {
      raiseError(
        'Choose the question paper. It is what establishes the questions and '
        'how many marks each is worth.',
      );
      return false;
    }
    if (!aiSettings.hasOcrServer) {
      raiseError(Workspace.notReadyMessage);
      return false;
    }
    if (!aiSettings.roles
        .chain(ModelRole.marker)
        .any((String model) => aiSettings.providers.of(model)?.isConfigured ?? false)) {
      raiseError(markerNotReadyMessage);
      return false;
    }
    if (script.document.contentHash == paper.contentHash) {
      raiseError(
        'The answer sheet and the question paper are the same document '
        '("${script.document.fileName}"). Choose the student\'s completed '
        'script as the answer sheet, and the question paper — with or without '
        'its mark scheme — as the question paper.',
      );
      return false;
    }
    return true;
  }

  /// Runs the pipeline for one script. Returns null when a stage before
  /// marking failed, with the reason recorded on the script; rethrows a
  /// cancellation.
  @override
  Future<ExamAssessment?> runScript(MarkedScript script, CancellationToken token) async {
    script.processing = true;
    script.error = null;
    try {
      final ExamAssessment assessment = await pipelineOf().run(
        answerSheet: script.document,
        questionPaper: chosenPaper!,
        guidance: chosenGuidance.trimmed,
        teacherTranscriptions: script.transcriptions,
        teacherAssignments: script.assignments,
        strictness: paperStrictness,
        cancel: token,
        onUpdate: (ProcessingJob job) {
          final ProcessingJob? previous = currentJob;
          currentJob = job;
          statusText = job.message;
          statusError = false;
          // Within a stage only the progress moves, and only the widgets
          // showing it need to hear; a new job or stage changes what the
          // window shows.
          if (previous == null || previous.jobId != job.jobId || previous.stage != job.stage) {
            notifyListeners();
          } else {
            progressPulse.pulse();
          }
        },
      );
      script.assessment = assessment;
      currentJob = assessment.job;
      script.correctionsPending = false;
      if (assessment.result == null) script.error = assessment.job.error;
      return assessment;
    } on CancelledException {
      rethrow;
    } on AppException catch (error) {
      script.error = error.message;
      fail('The run stopped.', error.message);
      return null;
    } catch (error) {
      // A pipeline failure must never take the application down.
      script.error = 'Unexpected error: $error';
      fail('The run stopped.', script.error!);
      return null;
    } finally {
      script.processing = false;
      // The run may have written the paper's key.
      unawaited(refreshAiKey());
    }
  }

  /// When the marker's allowance comes back, if it is used up now.
  DateTime? get markingBackAt {
    final UsageMonitor? usage = this.usage;
    if (usage == null) return null;
    final List<DateTime> back = <DateTime>[
      for (final String model in markersInUse)
        if (usage.exhaustedUntil(model) case final DateTime until) until,
    ];
    if (back.isEmpty || back.length < markersInUse.length) return null;
    back.sort();
    return back.first;
  }

  static String clockText(DateTime time) {
    final DateTime local = time.toLocal();
    final int hour = local.hour % 12 == 0 ? 12 : local.hour % 12;
    return '$hour:${local.minute.toString().padLeft(2, '0')} ${local.hour < 12 ? 'AM' : 'PM'}';
  }

  /// Stops the run. Finished stages stay cached.
  void cancelProcessing() {
    final CancellationToken? token = runToken;
    if (token == null) return;
    setStatus('Cancelling…');
    token.cancel();
  }

  String summarise(CorrectionResult result) {
    final int count = result.questions.length;
    final StringBuffer summary = StringBuffer(
      'Marked $count question${count == 1 ? '' : 's'}: '
      '${formatMarks(result.totalMarks)} / '
      '${formatMarks(result.maximumTotalMarks)} '
      '(${formatPercentage(result.percentage)}).',
    );
    if (result.needsReviewCount > 0) {
      summary.write(' ${result.needsReviewCount} need your review.');
    }
    return summary.toString();
  }
}
