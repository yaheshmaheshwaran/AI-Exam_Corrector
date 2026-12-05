import 'dart:io';

import 'package:exam_corrector/domain/exam_document.dart';
import 'package:exam_corrector/features/workspace.dart';
import 'package:exam_corrector/marking/rubric/strictness.dart';
import 'package:exam_corrector/services/review/teacher_work_store.dart';

/// How strictly the paper is marked — Easy, Medium or Hard — kept per
/// question paper.
mixin StrictnessFeature on Workspace {
  MarkingStrictness get strictness => paperStrictness;

  /// The mode the script on screen was marked in; null before marking.
  MarkingStrictness? get markedStrictness => switch (result?.strictness) {
        null || '' => null,
        final String mode => MarkingStrictness.fromWire(mode),
      };

  @override
  Future<void> loadStrictness() async {
    final SelectedDocument? paper = chosenPaper;
    MarkingStrictness mode = MarkingStrictness.medium;
    if (paper != null) {
      try {
        mode = MarkingStrictness.fromWire(await TeacherWorkStore(pipelineOf().store).strictness(paper.contentHash));
      } on IOException {
        mode = MarkingStrictness.medium;
      }
    }
    paperStrictness = mode;
    notifyListeners();
  }

  /// Marks the paper as [mode] from now on. A script already marked in
  /// another mode is marked again — its pages and mapping are kept, only the
  /// judging is redone, and a mode marked before comes straight back.
  Future<void> setStrictness(MarkingStrictness mode) async {
    if (isBusy || mode == paperStrictness) return;
    paperStrictness = mode;
    notifyListeners();
    final SelectedDocument? paper = chosenPaper;
    if (paper != null) {
      try {
        await TeacherWorkStore(pipelineOf().store).saveStrictness(paper.contentHash, mode.name);
      } on IOException catch (error) {
        fail('The marking mode could not be saved.', '$error');
      }
    }
    if (result != null && markedStrictness != mode) {
      setStatus('Marking again as ${mode.label}…');
      await startCorrection();
    } else {
      setStatus('Marking mode: ${mode.label}. ${mode.description}');
    }
  }
}
