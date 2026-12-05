import 'package:exam_corrector/domain/exam_assessment.dart';
import 'package:exam_corrector/services/export/report_exporter.dart';
import 'package:exam_corrector/features/workspace.dart';

/// A script's report, saved where the teacher chooses.
mixin ExportFeature on Workspace {
  // --------------------------------------------------------------------------
  // Export
  // --------------------------------------------------------------------------

  /// Writes the current script's marks out; returns the saved path, or null.
  Future<String?> exportReport(ReportFormat format) async {
    final ExamAssessment? marked = assessment;
    if (marked == null || marked.result == null) return null;

    final String? path = await picker.pickSaveLocation(
      suggestedName: reportExporter.suggestedName(marked, format),
      extension: format.extension,
    );
    if (path == null) return null;
    return writeFile(path, reportExporter.export(marked, reviews, format));
  }
}
