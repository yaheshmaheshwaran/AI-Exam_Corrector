import 'dart:io';

import 'package:exam_corrector/core/async/cancellation.dart';
import 'package:exam_corrector/domain/evidence.dart';
import 'package:exam_corrector/domain/exam_document.dart';
import 'package:exam_corrector/domain/json_read.dart';

/// Stage 3 of the pipeline: an answer sheet's pages read into regions and
/// evidence. The OCR server's reader (`lib/scanning/ocr_page_reader.dart`)
/// is the one in use; the Gemini page reader stays until it is deleted.
abstract class ScriptReader {
  /// Changes whenever what [read] returns would change, so a cached readout
  /// from another reader or version is never reused.
  String get fingerprint;

  Future<PageReadout> read(
    List<ExamPage> pages, {
    required Directory cropFolder,
    void Function(String message)? onProgress,
    CancellationToken? cancel,
  });
}

/// What the reader made of a set of pages.
class PageReadout {
  const PageReadout({
    required this.pages,
    required this.handwriting,
    required this.visuals,
    required this.models,
    this.warnings = const <String>[],
  });

  /// The pages, each with its regions.
  final List<ExamPage> pages;
  final Map<String, HandwritingEvidence> handwriting;
  final Map<String, VisualEvidence> visuals;

  /// Which model read each page, by page number.
  final Map<int, String> models;
  final List<String> warnings;

  EvidenceSet get evidence => EvidenceSet(handwriting: handwriting, visuals: visuals);

  JsonMap toJson() => <String, Object?>{
        'pages': <JsonMap>[for (final ExamPage page in pages) page.toJson()],
        'handwriting': <JsonMap>[for (final HandwritingEvidence e in handwriting.values) e.toJson()],
        'visuals': <JsonMap>[for (final VisualEvidence v in visuals.values) v.toJson()],
        'models': <String, Object?>{for (final MapEntry<int, String> e in models.entries) '${e.key}': e.value},
        'warnings': warnings,
      };

  static PageReadout? fromJson(JsonMap json) {
    final List<ExamPage> pages = readObjects(json['pages'], ExamPage.fromJson);
    if (pages.isEmpty) return null;
    return PageReadout(
      pages: pages,
      handwriting: <String, HandwritingEvidence>{
        for (final HandwritingEvidence e in readObjects(json['handwriting'], HandwritingEvidence.fromJson)) e.regionId: e,
      },
      visuals: <String, VisualEvidence>{
        for (final VisualEvidence v in readObjects(json['visuals'], VisualEvidence.fromJson)) v.regionId: v,
      },
      models: <int, String>{
        for (final MapEntry<String, Object?> e in (readMap(json['models']) ?? const <String, Object?>{}).entries)
          if (int.tryParse(e.key) case final int page) page: readString(e.value) ?? '',
      },
      warnings: readStringList(json['warnings']),
    );
  }
}

