import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'package:exam_corrector/core/async/cancellation.dart';
import 'package:exam_corrector/core/errors/app_exception.dart';
import 'package:exam_corrector/domain/evidence.dart';
import 'package:exam_corrector/domain/exam_document.dart';
import 'package:exam_corrector/domain/json_read.dart';
import 'package:exam_corrector/marking/script/script_reader.dart';
import 'package:exam_corrector/marking/stage_store.dart';
import 'package:exam_corrector/scanning/ocr_server_client.dart';
import 'package:exam_corrector/scanning/scan_mapper.dart';

/// Reads an answer sheet's pages on the OCR server.
///
/// Every page's server result is saved as soon as it arrives, keyed by the
/// page image itself, so a scan stopped part-way — the Kaggle notebook went
/// off, the teacher pressed Stop — continues from the next unread page.
/// What is saved is the server's own result, not the mapping of it: a change
/// to [ScanMapper] never needs the pages read again.
class OcrPageReader implements ScriptReader {
  OcrPageReader(this._client, this._store, {this.parallel = 3});

  final OcrServerClient _client;
  final StageStore _store;

  /// Pages in flight at once. The server reads 4 at a time; 3 leaves room
  /// for another job without making this one wait.
  final int parallel;

  static const String schema = 'scan:v1';

  @override
  String get fingerprint => '$schema:${ScanMapper.version}';

  @override
  Future<PageReadout> read(
    List<ExamPage> pages, {
    required Directory cropFolder,
    void Function(String message)? onProgress,
    CancellationToken? cancel,
  }) async {
    final Map<int, ScannedPage> scanned = <int, ScannedPage>{};
    int done = 0;
    ScanServerException? offline;

    Future<void> readOne(ExamPage page) async {
      final JsonMap result = await serverResult(page, cancel: cancel);
      scanned[page.pageNumber] = ScanMapper.page(result, page);
      done++;
      onProgress?.call('Read $done of ${pages.length} pages');
    }

    final Iterator<ExamPage> queue = pages.iterator;
    final List<String> warnings = <String>[];
    Future<void> worker() async {
      while (offline == null) {
        cancel?.throwIfCancelled();
        if (!queue.moveNext()) return;
        final ExamPage page = queue.current;
        try {
          await readOne(page);
        } on ScanServerException catch (error) {
          // The server is gone: stop asking. A page it could not read is
          // reported, and the rest go on.
          if (error.offline) {
            offline = error;
            return;
          }
          warnings.add(error.message);
        }
      }
    }

    onProgress?.call('Reading ${pages.length} pages');
    await Future.wait(<Future<void>>[for (int i = 0; i < parallel.clamp(1, pages.length); i++) worker()]);
    if (offline case final ScanServerException error) {
      throw ScanServerException(
        '${error.message}\n\n$done of ${pages.length} pages were read before it stopped; they are kept.',
        offline: true,
      );
    }

    final List<ExamPage> readPages = <ExamPage>[];
    final Map<String, HandwritingEvidence> handwriting = <String, HandwritingEvidence>{};
    final Map<String, VisualEvidence> visuals = <String, VisualEvidence>{};
    final Map<int, String> models = <int, String>{};
    for (final ExamPage page in pages) {
      final ScannedPage? result = scanned[page.pageNumber];
      if (result == null) {
        warnings.add('Page ${page.pageNumber} could not be read.');
        readPages.add(page);
        continue;
      }
      readPages.add(page.copyWith(regions: result.regions, isBlank: result.blank, detector: result.model));
      handwriting.addAll(result.handwriting);
      visuals.addAll(result.visuals);
      models[page.pageNumber] = result.model;
      warnings.addAll(result.warnings.where(_worthShowing));
    }
    return PageReadout(pages: readPages, handwriting: handwriting, visuals: visuals, models: models, warnings: warnings);
  }

  /// The server's result for [page]: from the cache when this image was read
  /// before, otherwise read now and saved.
  Future<JsonMap> serverResult(ExamPage page, {CancellationToken? cancel}) async {
    final String? path = page.imagePath;
    if (path == null) throw ScanServerException('Page ${page.pageNumber} has no image.', page: page.pageNumber);
    final List<int> bytes = await File(path).readAsBytes();
    final String document = page.pageId.split(':').first;
    final String key = 'scan-$schema-${sha256.convert(bytes).toString().substring(0, 24)}';
    final JsonMap? cached = await _store.read(document, key);
    if (cached != null) return cached;
    final JsonMap result = await _client.scanPage(bytes, ScanKind.handwritten, page: page.pageNumber, cancel: cancel);
    await _store.write(document, key, result);
    return result;
  }

  /// Server notes a teacher can act on; timing and replay notes are not.
  static bool _worthShowing(String warning) => !warning.contains('replayed from saved result');
}
