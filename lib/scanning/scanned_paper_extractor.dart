import 'dart:io';


import 'package:exam_corrector/core/async/cancellation.dart';
import 'package:exam_corrector/domain/exam_document.dart';
import 'package:exam_corrector/domain/json_read.dart';
import 'package:exam_corrector/domain/question_paper.dart';
import 'package:exam_corrector/marking/contracts.dart';
import 'package:exam_corrector/marking/stage_store.dart';
import 'package:exam_corrector/scanning/ocr_server_client.dart';
import 'package:exam_corrector/scanning/scan_mapper.dart';

/// Reads a question paper that has no text of its own (a scan or a photo)
/// on the OCR server as typed pages, then hands the text to [inner] — the
/// same rules, and the same AI fallback, a digital paper gets.
///
/// A paper with a text layer goes straight to [inner]: its own text is exact.
class ScannedPaperExtractor implements QuestionPaperExtractor {
  const ScannedPaperExtractor({required this.inner, required this.client, required this.store});

  final QuestionPaperExtractor inner;

  /// Null when no server address is set; a scanned paper then cannot be read.
  final OcrServerClient? Function() client;
  final StageStore store;

  @override
  String get fingerprint => 'scanned-paper:v1:${inner.fingerprint}';

  @override
  Future<QuestionPaper> extract(
    QuestionPaperSourceData source, {
    StageProgress? onProgress,
    CancellationToken? cancel,
  }) async {
    if (source.text != null || source.pages.isEmpty) {
      return inner.extract(source, onProgress: onProgress, cancel: cancel);
    }
    final OcrServerClient? server = client();
    if (server == null) {
      // No server: the inner extractor does what it can with the images.
      return inner.extract(source, onProgress: onProgress, cancel: cancel);
    }
    final List<String> texts = <String>[];
    for (final ExamPage page in source.pages) {
      cancel?.throwIfCancelled();
      onProgress?.call('Reading question paper page ${page.pageNumber} of ${source.pages.length}…',
          page.pageNumber / source.pages.length);
      texts.add(ScanMapper.typedText(await _typed(server, page, cancel)));
    }
    return inner.extract(
      QuestionPaperSourceData(document: source.document, text: texts.join('\n\n'), pages: source.pages),
      onProgress: onProgress,
      cancel: cancel,
    );
  }

  Future<JsonMap> _typed(OcrServerClient server, ExamPage page, CancellationToken? cancel) async {
    final String document = page.pageId.split(':').first;
    final String key = 'typed-scan:v1-p${page.pageNumber}';
    final JsonMap? cached = await store.read(document, key);
    if (cached != null) return cached;
    final String? path = page.imagePath;
    if (path == null) return const <String, Object?>{};
    final JsonMap result = await server.scanPage(
      await File(path).readAsBytes(),
      ScanKind.typed,
      page: page.pageNumber,
      cancel: cancel,
    );
    await store.write(document, key, result);
    return result;
  }
}
