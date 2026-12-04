import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:exam_corrector/core/errors/app_exception.dart';
import 'package:exam_corrector/domain/json_read.dart';
import 'package:exam_corrector/scanning/ocr_server_client.dart';

OcrServerClient _client(MockClientHandler handler, {int retries = 0}) => OcrServerClient(
      'https://x.trycloudflare.com/k/key/',
      httpClient: MockClient(handler),
      pollEvery: Duration.zero,
      retries: retries,
    );

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: const <String, String>{'content-type': 'application/json'});

void main() {
  test('the address is cleaned of a trailing slash or /health', () {
    expect(OcrServerClient.normalise(' https://a.b/k/x/health '), 'https://a.b/k/x');
    expect(OcrServerClient.normalise('https://a.b/k/x///'), 'https://a.b/k/x');
  });

  test('a page is sent as a job, then checked on until it is read', () async {
    int checks = 0;
    late JsonMap sent;
    final OcrServerClient client = _client((http.Request request) async {
      if (request.method == 'POST') {
        expect(request.url.path, '/k/key/jobs');
        sent = readMap(jsonDecode(request.body))!;
        return _json(<String, Object?>{'id': 'j1'});
      }
      expect(request.url.path, '/k/key/jobs/j1');
      checks++;
      return checks < 3
          ? _json(<String, Object?>{'state': 'running'})
          : _json(<String, Object?>{
              'state': 'done',
              'result': <String, Object?>{'schema': 'scan:v1', 'lines': <Object?>[]},
            });
    });
    final JsonMap result = await client.scanPage(<int>[1, 2, 3], ScanKind.handwritten, page: 4);
    expect(result['schema'], 'scan:v1');
    expect(checks, 3);
    expect(sent['kind'], 'handwritten');
    expect(base64Decode(sent['image']! as String), <int>[1, 2, 3]);
  });

  test("a page the server could not read says why, and is not taken for the server being off", () async {
    final OcrServerClient client = _client((http.Request request) async => request.method == 'POST'
        ? _json(<String, Object?>{'id': 'j1'})
        : _json(<String, Object?>{'state': 'failed', 'error': 'layout/lines failed: timeout'}));
    await expectLater(
      client.scanPage(<int>[1], ScanKind.handwritten, page: 2),
      throwsA(isA<ScanServerException>()
          .having((ScanServerException e) => e.offline, 'offline', isFalse)
          .having((ScanServerException e) => e.message, 'message', contains('page 2'))),
    );
  });

  test('a tunnel with no server behind it means the server is off', () async {
    final OcrServerClient client = _client((http.Request request) async => http.Response('error code: 530', 530));
    await expectLater(
      client.scanPage(<int>[1], ScanKind.handwritten),
      throwsA(isA<ScanServerException>()
          .having((ScanServerException e) => e.offline, 'offline', isTrue)
          .having((ScanServerException e) => e.message, 'message', contains('Reading server offline'))),
    );
  });

  test('health reports which readers are up', () async {
    final OcrServerClient client = _client((http.Request request) async => _json(<String, Object?>{
          'ok': false,
          'server_version': '1.0.0',
          'models': <String, Object?>{'nanonets': true, 'paddle_vl': false},
        }));
    final ScanServerHealth health = await client.health();
    expect(health.ok, isFalse);
    expect(health.summary, contains('paddle_vl'));
  });
}
