import 'package:exam_corrector/domain/exam_document.dart';
import 'package:exam_corrector/domain/geometry.dart';
import 'package:exam_corrector/domain/json_read.dart';

/// Where one question sits on the question paper's pages.
class PaperSnap {
  const PaperSnap({required this.pageNumber, required this.box});

  final int pageNumber;

  /// On 0–1 of the page: the question's rows, full width.
  final NormalizedBox box;

  JsonMap toJson() => <String, Object?>{'page': pageNumber, 'box': box.toJson()};

  static PaperSnap? fromJson(JsonMap json) {
    final int? page = readInt(json['page']);
    final NormalizedBox? box = NormalizedBox.fromJson(json['box']);
    return page == null || box == null ? null : PaperSnap(pageNumber: page, box: box);
  }
}

/// The question paper's page images, and where each question is on them:
/// what the mapping view cuts each question's snap from.
class PaperSnaps {
  const PaperSnaps({required this.pages, required this.questions});

  final List<ExamPage> pages;

  /// Keyed by question ID.
  final Map<String, PaperSnap> questions;

  ExamPage? page(int number) {
    for (final ExamPage page in pages) {
      if (page.pageNumber == number) return page;
    }
    return null;
  }

  JsonMap toJson() => <String, Object?>{
        'pages': <JsonMap>[for (final ExamPage page in pages) page.toJson()],
        'questions': <String, Object?>{
          for (final MapEntry<String, PaperSnap> e in questions.entries) e.key: e.value.toJson(),
        },
      };

  static PaperSnaps? fromJson(JsonMap json) {
    final List<ExamPage> pages = readObjects(json['pages'], ExamPage.fromJson);
    if (pages.isEmpty) return null;
    return PaperSnaps(
      pages: pages,
      questions: <String, PaperSnap>{
        for (final MapEntry<String, Object?> e in (readMap(json['questions']) ?? const <String, Object?>{}).entries)
          if (readMap(e.value) case final JsonMap snap)
            if (PaperSnap.fromJson(snap) case final PaperSnap found) e.key: found,
      },
    );
  }
}
