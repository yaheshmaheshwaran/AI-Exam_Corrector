import 'dart:io';

import 'package:exam_corrector/core/errors/app_exception.dart';
import 'package:exam_corrector/domain/exam_document.dart';
import 'package:exam_corrector/domain/processing_job.dart';
import 'package:exam_corrector/domain/teacher_review.dart';
import 'package:exam_corrector/models/marking_guidance.dart';
import 'package:exam_corrector/services/review/teacher_work_store.dart';
import 'package:exam_corrector/state/marked_script.dart';
import 'package:exam_corrector/features/workspace.dart';

/// Choosing the student's script and the question paper, the teacher's
/// guidance, and the work saved for the script.
mixin InputsFeature on Workspace {
  /// Chooses the student's answer script, replacing any chosen before.
  Future<void> chooseAnswerSheet() async {
    if (isBusy) return;
    final String? path = await picker.pickDocument();
    if (path == null) return;
    choosing = true;
    setStatus('Checking the answer sheet…');
    try {
      final SelectedDocument document = await documentInspector.inspect(path, DocumentRole.answerSheet);
      final MarkedScript script = MarkedScript(document);
      scriptList
        ..clear()
        ..add(script);
      shownIndex = 0;
      currentJob = null;
      await loadSavedWork(script);
      setStatus('Answer sheet ready: ${describe(document)}.');
      await loadResumable();
    } on AppException catch (error) {
      fail('The answer sheet could not be read.', error.message);
    } finally {
      choosing = false;
      notifyListeners();
    }
  }

  Future<void> chooseQuestionPaper() async {
    if (isBusy) return;
    final String? path = await picker.pickDocument();
    if (path == null) return;

    choosing = true;
    setStatus('Checking the question paper…');
    try {
      chosenPaper = await documentInspector.inspect(path, DocumentRole.questionPaper);
      // A different paper means every mark so far was against the wrong
      // questions.
      for (final MarkedScript script in scriptList) {
        script.assessment = null;
        script.error = null;
      }
      currentJob = null;
      setStatus('Question paper ready: ${describe(chosenPaper!)}.');
      for (final MarkedScript script in scriptList) {
        await loadSavedWork(script);
      }
      await loadResumable();
      await loadTeacherKey();
      await loadStrictness();
      await refreshAiKey();
    } on AppException catch (error) {
      chosenPaper = null;
      fail('The question paper could not be read.', error.message);
    } finally {
      choosing = false;
      notifyListeners();
    }
  }

  /// Picks up the teacher's earlier work on a script: its corrections and,
  /// with a question paper chosen, its reviews.
  @override
  Future<void> loadSavedWork(MarkedScript script) async {
    final SelectedDocument? paper = chosenPaper;
    try {
      final TeacherWorkStore work = TeacherWorkStore(pipelineOf().store);
      script.transcriptions = await work.transcriptions(script.document.contentHash);
      script.reviews = paper == null
          ? const TeacherReviewBook()
          : await work.reviews(script.document.contentHash, paper.contentHash);
      script.assignments = paper == null
          ? const <String, String>{}
          : await work.assignments(script.document.contentHash, paper.contentHash);
    } on IOException {
      // Saved work is a convenience; its absence is not an error.
    }
  }

  /// An unfinished run of a single script against this paper, to resume.
  @override
  Future<void> loadResumable() async {
    resumable = null;
    final SelectedDocument? paper = chosenPaper;
    if (scriptList.isEmpty || paper == null) return;
    try {
      final ProcessingJob? last = await pipelineOf().lastJob(scriptList.first.document, paper);
      if (last != null &&
          (last.stage == ProcessingStage.failed ||
              last.stage == ProcessingStage.cancelled)) {
        resumable = last;
        setStatus(
          'An unfinished run of these papers was found — Scan & mark will resume '
          'from ${(last.failedStage ?? ProcessingStage.rendering).label.toLowerCase()}.',
        );
      }
    } on IOException {
      // As above.
    }
  }


  /// The teacher's optional marking notes. Notifies only when it changes
  /// between empty and not, so typing does not rebuild the results.
  void setGuidance(String text) {
    final bool wasEmpty = chosenGuidance.isEmpty;
    chosenGuidance = MarkingGuidance(text);
    if (wasEmpty != chosenGuidance.isEmpty) notifyListeners();
  }

  void clearGuidance() {
    if (isBusy) return;
    chosenGuidance = const MarkingGuidance.none();
    chosenGuidanceFile = null;
    notifyListeners();
  }

  /// Loads marking guidance from a text, Markdown or PDF file.
  Future<void> loadGuidanceFile() async {
    if (isBusy) return;
    final String? path = await picker.pickGuidance();
    if (path == null) return;
    try {
      final String text = path.toLowerCase().endsWith('.pdf')
          ? await pdfReader.extractText(path)
          : await File(path).readAsString();
      chosenGuidance = MarkingGuidance(
        text.split('\n').where((String l) => !l.startsWith('--- Page ')).join('\n').trim(),
      );
      chosenGuidanceFile = path.split(RegExp(r'[/\\]')).last;
      setStatus('Marking guidance loaded from $chosenGuidanceFile.');
    } on AppException catch (error) {
      fail('The guidance file could not be read.', error.message);
    } on IOException catch (error) {
      fail('The guidance file could not be read.', '$error');
    }
  }
}
