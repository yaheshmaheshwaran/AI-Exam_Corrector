import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'package:exam_corrector/core/async/cancellation.dart';
import 'package:exam_corrector/core/errors/app_exception.dart';
import 'package:exam_corrector/domain/json_read.dart';

/// Which reading path a page takes on the OCR server.
enum ScanKind {
  /// A student's answer sheet: Nanonets reads, PaddleOCR-VL places, TrOCR
  /// checks spellings.
  handwritten,

  /// A typed document (a scanned question paper): Markdown with tables.
  typed,
}

/// What the server's health check said.
class ScanServerHealth {
  const ScanServerHealth({required this.ok, required this.models, required this.version, this.replay = false});

  final bool ok;

  /// Each model's name and whether it is up.
  final Map<String, bool> models;
  final String version;

  /// Serving saved results (the development server), not running models.
  final bool replay;

  String get summary {
    final List<String> down = <String>[
      for (final MapEntry<String, bool> m in models.entries)
        if (!m.value) m.key,
    ];
    if (ok) return 'Connected — all ${models.length} readers are up (server $version${replay ? ', saved results' : ''}).';
    return 'Connected, but not ready: ${down.join(', ')} not up yet.';
  }
}

/// Talks to the Marklume OCR server (`ocr_server/`, run on Kaggle).
///
/// A page is sent as a job, then checked on every [pollEvery] until it is
/// read: one request never has to outlast the tunnel's 100-second limit, so a
/// slow page is never cut off.
class OcrServerClient {
  OcrServerClient(
    String address, {
    http.Client? httpClient,
    this.pollEvery = const Duration(seconds: 2),
    this.pageLimit = const Duration(minutes: 10),
    this.retries = 2,
    this.requestTimeout = const Duration(seconds: 60),
  })  : address = normalise(address),
        _http = httpClient ?? http.Client();

  /// The address as the notebook printed it: `https://…/k/<key>`.
  final String address;
  final http.Client _http;
  final Duration pollEvery;
  final Duration pageLimit;

  /// Network failures retried before the server counts as offline.
  final int retries;
  final Duration requestTimeout;

  static const String offlineMessage =
      'Reading server offline — start the Kaggle notebook (Run all) and paste the address it prints '
      'into Settings → Reading server. Pages already read are kept; press Scan again to continue.';

  /// Trims spaces and a trailing slash or `/health` someone copied along.
  static String normalise(String address) {
    String a = address.trim();
    while (a.endsWith('/')) {
      a = a.substring(0, a.length - 1);
    }
    if (a.endsWith('/health')) a = a.substring(0, a.length - '/health'.length);
    return a;
  }

  Future<ScanServerHealth> health() async {
    final JsonMap body = await _send(() => _http.get(Uri.parse('$address/health')));
    final JsonMap models = readMap(body['models']) ?? const <String, Object?>{};
    return ScanServerHealth(
      ok: readBool(body['ok']) ?? false,
      models: <String, bool>{for (final MapEntry<String, Object?> m in models.entries) m.key: m.value == true},
      version: readString(body['server_version']) ?? '?',
      replay: readBool(body['replay']) ?? false,
    );
  }

  /// Reads one page image; returns the server's page result (`scan:v1`).
  Future<JsonMap> scanPage(List<int> image, ScanKind kind, {int? page, CancellationToken? cancel}) async {
    cancel?.throwIfCancelled();
    final JsonMap submitted = await _send(
      () => _http.post(
        Uri.parse('$address/jobs'),
        headers: const <String, String>{'content-type': 'application/json'},
        body: jsonEncode(<String, Object?>{'kind': kind.name, 'image': base64Encode(image)}),
      ),
      page: page,
    );
    final String? id = readString(submitted['id']);
    if (id == null) throw ScanServerException('The reading server gave no job id.', page: page);

    final DateTime deadline = DateTime.now().add(pageLimit);
    while (true) {
      cancel?.throwIfCancelled();
      await Future<void>.delayed(pollEvery);
      cancel?.throwIfCancelled();
      final JsonMap job = await _send(() => _http.get(Uri.parse('$address/jobs/$id')), page: page);
      switch (readString(job['state'])) {
        case 'done':
          return readMap(job['result']) ??
              (throw ScanServerException('The reading server returned an empty page.', page: page));
        case 'failed':
          throw ScanServerException(
            'The reading server could not read ${page == null ? 'the page' : 'page $page'}: '
            '${readString(job['error']) ?? 'no reason given'}',
            page: page,
          );
      }
      if (DateTime.now().isAfter(deadline)) {
        throw ScanServerException(
          '${page == null ? 'A page' : 'Page $page'} took longer than ${pageLimit.inMinutes} minutes to read.',
          page: page,
        );
      }
    }
  }

  /// One request, retried on network failures; HTTP errors are reported.
  Future<JsonMap> _send(Future<http.Response> Function() request, {int? page}) async {
    Object? lastError;
    for (int attempt = 0; attempt <= retries; attempt++) {
      if (attempt > 0) await Future<void>.delayed(Duration(seconds: 2 * attempt));
      try {
        final http.Response response = await request().timeout(requestTimeout);
        if (response.statusCode == 200) {
          final Object? decoded = jsonDecode(utf8.decode(response.bodyBytes));
          return readMap(decoded) ?? const <String, Object?>{};
        }
        // A tunnel with no server behind it (Cloudflare 502/530, wrong key
        // 404) means the address is stale.
        if (<int>{404, 502, 503, 521, 523, 530}.contains(response.statusCode) && _looksLikeTunnel(response)) {
          lastError = 'HTTP ${response.statusCode}';
          continue;
        }
        throw ScanServerException(
          'The reading server answered ${response.statusCode}: ${_detail(response)}',
          page: page,
        );
      } on ScanServerException {
        rethrow;
      } on SocketException catch (error) {
        lastError = error;
      } on TimeoutException catch (error) {
        lastError = error;
      } on http.ClientException catch (error) {
        lastError = error;
      } on FormatException catch (error) {
        lastError = error;
      }
    }
    throw ScanServerException('$offlineMessage\n(Last error: $lastError)', offline: true, page: page);
  }

  static bool _looksLikeTunnel(http.Response response) {
    final String body = response.body;
    return response.statusCode != 404 || body.contains('not found') || body.isEmpty;
  }

  static String _detail(http.Response response) {
    try {
      final JsonMap? body = readMap(jsonDecode(response.body));
      return readString(body?['detail']) ?? response.body;
    } on FormatException {
      return response.body.length > 200 ? '${response.body.substring(0, 200)}…' : response.body;
    }
  }

  void close() => _http.close();
}
