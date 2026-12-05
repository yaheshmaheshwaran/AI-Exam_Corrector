import 'package:exam_corrector/domain/exam_assessment.dart';
import 'package:exam_corrector/features/workspace.dart';
import 'package:exam_corrector/features/exam_setup/inputs.dart';
import 'package:exam_corrector/features/exam_setup/answer_key.dart';
import 'package:exam_corrector/features/accounts/publishing.dart';
import 'package:exam_corrector/features/marking_run/marking_run.dart';
import 'package:exam_corrector/features/marking_style/strictness.dart';
import 'package:exam_corrector/features/results/review.dart';
import 'package:exam_corrector/features/results/export.dart';
import 'package:exam_corrector/features/settings/settings.dart';

export 'package:exam_corrector/state/marked_script.dart';

/// Owns the workflow: the student's script, the question paper and optional
/// guidance in; the script scanned, mapped, marked and checked out; then the
/// teacher's review.
///
/// Holds no marking logic of its own. It is the shared [Workspace] with every
/// feature mixed in; each feature lives in its own file under `lib/features/`.
class CorrectionController extends Workspace
    with
        InputsFeature,
        AnswerKeyFeature,
        StrictnessFeature,
        PublishingFeature,
        MarkingRunFeature,
        ReviewFeature,
        ExportFeature,
        SettingsFeature {
  CorrectionController({
    required super.config,
    required super.ai,
    required super.pipeline,
    super.inspector,
    super.filePicker,
    super.settings,
    super.pdfService,
    super.keyReader,
    super.exporter,
    super.usage,
    super.results,
    super.modelCheck,
    super.aiLoader,
    super.clock,
  });
}

/// Convenience for widgets: a question's region pages, for the evidence list.
extension RegionPages on ExamAssessment {
  List<int> pagesOf(Iterable<String> regionIds) => <int>{
        for (final String id in regionIds)
          if (region(id) case final region?) region.pageNumber,
      }.toList()
        ..sort();
}
