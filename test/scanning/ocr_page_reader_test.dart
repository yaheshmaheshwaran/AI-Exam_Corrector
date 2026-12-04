import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:exam_corrector/core/errors/app_exception.dart';
import 'package:exam_corrector/domain/exam_document.dart';
import 'package:exam_corrector/marking/script/script_reader.dart';
import 'package:exam_corrector/scanning/ocr_page_reader.dart';
import 'package:exam_corrector/scanning/ocr_server_client.dart';

import '../state/fakes.dart' show MemoryArtifactStore;
import 'scan_fixtures.dart';

void main() {
  late Directory folder;
  late List<ExamPage> pages;

  setUp(() async {
    folder = await Directory.systemTemp.createTemp('scan');
    pages = <ExamPage>[
      for (int n = 1; n <= 3; n++)
        ExamPage(
          pageId: 'doc:p$n',
          pageNumber: n,
          width: 1653,
          height: 2339,
          imagePath: (await File('${folder.path}/page_$n.jpg').writeAsBytes(<int>[n, n, n])).path,
        ),
    ];
  });
  tearDown(() => folder.delete(recursive: true));

  /// A server that reads pages until [offlineAfter] pages, then is gone.
  OcrServerClient server(List<int> read, {int? offlineAfter}) {
    int jobs = 0;
    final Map<String, int> pageOf = <String, int>{};
    return OcrServerClient(
      'http://ocr.test/k/key',
      pollEvery: Duration.zero,
      retries: 0,
      httpClient: MockClient((http.Request request) async {
        if (request.method == 'POST') {
          if (offlineAfter != null && jobs >= offlineAfter) return http.Response('error code: 530', 530);
          final int page = base64Decode((jsonDecode(request.body) as Map<String, Object?>)['image']! as String).first;
          final String id = 'j${jobs++}';
          pageOf[id] = page;
          return http.Response(jsonEncode(<String, Object?>{'id': id}), 200);
        }
        final int page = pageOf[request.url.pathSegments.last]!;
        read.add(page);
        return http.Response(jsonEncode(<String, Object?>{'state': 'done', 'result': answerPage()}), 200);
      }),
    );
  }

  test('every page is read and mapped', () async {
    final List<int> read = <int>[];
    final PageReadout readout = await OcrPageReader(server(read), MemoryArtifactStore(), parallel: 1)
        .read(pages, cropFolder: folder);
    expect(read, <int>[1, 2, 3]);
    expect(readout.pages.every((ExamPage p) => p.regions.isNotEmpty), isTrue);
    expect(readout.models.length, 3);
    expect(readout.warnings.where((String w) => w.contains('replayed')), isEmpty);
  });

  test('a scan stopped by the server going off continues from the next page', () async {
    final MemoryArtifactStore store = MemoryArtifactStore();
    final List<int> first = <int>[];
    await expectLater(
      OcrPageReader(server(first, offlineAfter: 1), store, parallel: 1).read(pages, cropFolder: folder),
      throwsA(isA<ScanServerException>()
          .having((ScanServerException e) => e.offline, 'offline', isTrue)
          .having((ScanServerException e) => e.message, 'message', contains('1 of 3 pages were read'))),
    );
    expect(first, <int>[1]);

    final List<int> second = <int>[];
    final PageReadout readout =
        await OcrPageReader(server(second), store, parallel: 1).read(pages, cropFolder: folder);
    expect(second, <int>[2, 3], reason: 'page 1 comes from what was saved');
    expect(readout.pages.length, 3);
  });
}
