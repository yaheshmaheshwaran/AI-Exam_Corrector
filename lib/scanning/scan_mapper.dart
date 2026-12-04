import 'package:exam_corrector/domain/evidence.dart';
import 'package:exam_corrector/domain/exam_document.dart';
import 'package:exam_corrector/domain/geometry.dart';
import 'package:exam_corrector/domain/json_read.dart';
import 'package:exam_corrector/domain/page_region.dart';

/// One answer-sheet page from the OCR server, in the app's own terms.
class ScannedPage {
  const ScannedPage({
    required this.regions,
    required this.handwriting,
    required this.visuals,
    required this.blank,
    required this.model,
    this.warnings = const <String>[],
  });

  final List<PageRegion> regions;
  final Map<String, HandwritingEvidence> handwriting;
  final Map<String, VisualEvidence> visuals;
  final bool blank;

  /// The model that read the text (Nanonets, or GLM-OCR as backup).
  final String model;
  final List<String> warnings;
}

/// Turns the OCR server's page result (`scan:v1`, built by
/// `ocr_server/pipeline/combine.py`) into regions and evidence the matching
/// engine and the screens already understand.
///
/// - Every reader line becomes one region, in the reader's order. Its text is
///   the reader's, never edited; words the student struck through come back
///   wrapped in `~~ ~~`.
/// - Words the spelling check read slightly differently are uncertain spans:
///   the screens highlight them as possible misspellings.
/// - Drawings become diagram regions, placed among the lines by height.
/// - Ink the reader left out (`missed_rows`) becomes a check-only region
///   with the spelling check's text: listed for the teacher, never put into
///   an answer (on real scripts it is mostly examiner's ticks and the facing
///   page's edge).
/// - A section heading the student copied (`SECTION - C`) is a header: it
///   belongs to no answer.
/// - The facing page's edge (`edge_rows`) is left out.
class ScanMapper {
  const ScanMapper._();

  /// Changes whenever the mapping changes, so readouts cached by an older
  /// mapping are rebuilt from the saved server results.
  static const String version = 'scan-map:v3';

  /// A section heading the student copies from the paper: `SECTION - C`,
  /// `PART - A`, `Section-B.` It is context, never part of an answer.
  static final RegExp sectionHeading = RegExp(
    r'^\s*(?:SECTION|Section|PART|Part)\s*[-–:]?\s*(?:~~[A-Za-z]{1,3}~~\s*)?[A-Z][A-Z]?\s*[.:]?\s*$',
  );

  static const String engine = 'ocr-server';
  static const String checkEngine = 'ocr-server/spelling-check';

  /// Confidence of a line placed on its rows with a good match, a weak
  /// match, or no place on the page at all.
  static const double placed = 0.92;
  static const double weaklyPlaced = 0.8;
  static const double unplaced = 0.7;
  static const double missed = 0.4;

  /// How far below a drawing's top a label beside it can start.
  static const double diagramReach = 0.05;

  static ScannedPage page(JsonMap result, ExamPage page) {
    final String model = readString(readMap(result['models'])?['text']) ?? engine;
    final List<_Placed> items = <_Placed>[];
    final Map<String, HandwritingEvidence> handwriting = <String, HandwritingEvidence>{};
    final Map<String, VisualEvidence> visuals = <String, VisualEvidence>{};

    // Lines, in the reader's order.
    final List<JsonMap> lines = <JsonMap>[
      for (final Object? line in readList(result['lines']))
        if (readMap(line) case final JsonMap map) map,
    ];
    NormalizedBox? previous;
    for (int index = 0; index < lines.length; index++) {
      final JsonMap line = lines[index];
      final String raw = readRawString(line['text']) ?? '';
      if (raw.trim().isEmpty) continue;
      final String kind = readString(line['kind']) ?? 'text';
      final NormalizedBox? box = _box(line['box']);
      final double match = readDouble(line['match']) ?? 0;
      final String id = '${page.pageId}:s${items.length}';
      final String text = _withStrikes(raw, readList(line['struck_by_reader']));
      final double confidence = box == null ? unplaced : (match >= 0.6 ? placed : weaklyPlaced);
      // A signature or initials on an answer page is most often the
      // examiner's: kept on the page, never in an answer.
      final bool signature = kind == 'signature';
      final RegionType type = kind == 'footer'
          ? RegionType.footer
          : signature
              ? RegionType.marginNote
              : sectionHeading.hasMatch(text)
                  ? RegionType.header
                  : RegionType.handwrittenAnswer;
      // An unplaced line sits just below the line before it.
      final NormalizedBox where = box ??
          NormalizedBox(x: previous?.x ?? 0.1, y: (previous?.bottom ?? 0.05) + 0.002, width: previous?.width ?? 0.8, height: 0.01);
      previous = where;
      items.add(_Placed(
        index.toDouble(),
        PageRegion(
          regionId: id,
          pageId: page.pageId,
          pageNumber: page.pageNumber,
          type: type,
          box: where,
          confidence: confidence,
          readingOrder: 0,
          origin: signature ? RegionOrigin.checkOnly : RegionOrigin.vision,
          detectedText: text,
          lineBoxes: <NormalizedBox>[
            for (final Object? row in readList(line['rows']))
              if (_box(row) case final NormalizedBox rowBox) rowBox,
          ],
        ),
      ));
      if (type == RegionType.footer || type == RegionType.header) continue;
      handwriting[id] = HandwritingEvidence(
        regionId: id,
        readings: <HandwritingReading>[
          HandwritingReading(
            source: ReadingSource.ocrServer,
            text: text,
            confidence: confidence,
            engine: model,
            uncertainSpans: _misspellings(raw, text, readList(line['possible_misspellings'])),
            crossedOut: false,
          ),
        ],
      );
    }
    final List<double> tops = <double>[
      for (final _Placed item in items) item.region.box.y,
    ];

    // Drawings, where the reader put them among the lines; by height when
    // its text does not say.
    final List<double?> readerOrder = _diagramOrder(readRawString(result['markdown']) ?? '', lines, result['diagrams']);
    int drawing = 0;
    for (final Object? raw in readList(result['diagrams'])) {
      final JsonMap? diagram = readMap(raw);
      final double? order = drawing < readerOrder.length ? readerOrder[drawing] : null;
      drawing++;
      if (diagram == null) continue;
      final NormalizedBox? box = _box(diagram['box']);
      final String id = '${page.pageId}:d${visuals.length}';
      final String text = readRawString(diagram['text']) ?? '';
      items.add(_Placed(
        // A drawing's top edge often sits a little above the label beside
        // it ("13." level with the first box): by height, it goes after it.
        order ?? (box == null ? lines.length.toDouble() : _between(tops, box.y + (box.height / 2).clamp(0.0, diagramReach))),
        PageRegion(
          regionId: id,
          pageId: page.pageId,
          pageNumber: page.pageNumber,
          type: RegionType.diagram,
          box: box ?? const NormalizedBox(x: 0.1, y: 0.1, width: 0.8, height: 0.2),
          confidence: box == null ? unplaced : placed,
          readingOrder: 0,
          origin: RegionOrigin.vision,
          detectedText: text,
        ),
      ));
      visuals[id] = DiagramEvidence(
        regionId: id,
        description: text,
        confidence: box == null ? unplaced : placed,
        diagramKind: readString(diagram['kind']) ?? '',
        labels: _nodeLabels(text),
      );
    }

    // Writing the reader left out, with the check reader's rough text.
    for (final Object? raw in readList(result['missed_rows'])) {
      final JsonMap? row = readMap(raw);
      final NormalizedBox? box = _box(row?['box']);
      final String text = readRawString(row?['check_text'])?.trim() ?? '';
      if (row == null || box == null || text.isEmpty) continue;
      final String id = '${page.pageId}:m${items.length}';
      items.add(_Placed(
        _between(tops, box.y),
        PageRegion(
          regionId: id,
          pageId: page.pageId,
          pageNumber: page.pageNumber,
          type: RegionType.handwrittenAnswer,
          box: box,
          confidence: missed,
          readingOrder: 0,
          origin: RegionOrigin.checkOnly,
          detectedText: text,
        ),
      ));
      handwriting[id] = HandwritingEvidence(
        regionId: id,
        readings: <HandwritingReading>[
          HandwritingReading(
            source: ReadingSource.ocrServer,
            text: text,
            confidence: missed,
            engine: checkEngine,
            uncertainSpans: <UncertainSpan>[
              UncertainSpan(text: text, confidence: missed, start: 0, end: text.length),
            ],
          ),
        ],
      );
    }

    items.sort((_Placed a, _Placed b) => a.order.compareTo(b.order));
    final List<PageRegion> regions = <PageRegion>[
      for (int i = 0; i < items.length; i++) items[i].region.copyWith(readingOrder: i),
    ];
    return ScannedPage(
      regions: regions,
      handwriting: handwriting,
      visuals: visuals,
      blank: readBool(result['blank']) ?? false,
      model: model,
      warnings: <String>[
        for (final String warning in readStringList(result['warnings'])) 'Page ${page.pageNumber}: $warning',
      ],
    );
  }

  /// A typed page's text for the question-paper parser: table rows on lines
  /// of their own, cells apart, mark-up gone.
  static String typedText(JsonMap result) {
    String text = readRawString(result['markdown']) ?? '';
    text = text
        .replaceAll(RegExp(r'</tr\s*>', caseSensitive: false), '\n')
        .replaceAll(RegExp(r'</t[dh]\s*>', caseSensitive: false), '   ')
        .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
        .replaceAll(RegExp(r'<(watermark|page_number|signature)>.*?</\1>', dotAll: true), '')
        .replaceAll(RegExp(r'<[^>]+>'), '')
        .replaceAll(RegExp(r'\*\*|__|`'), '')
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>');
    return text
        .split('\n')
        .map((String line) => line.replaceAll(RegExp(r'[ \t]+$'), ''))
        .join('\n')
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();
  }

  /// `[x1, y1, x2, y2]` on 0–1 of the page.
  static NormalizedBox? _box(Object? raw) {
    final List<Object?> values = readList(raw);
    if (values.length != 4) return null;
    final List<double?> v = <double?>[for (final Object? value in values) readDouble(value)];
    if (v.any((double? n) => n == null)) return null;
    final double x1 = v[0]!, y1 = v[1]!, x2 = v[2]!, y2 = v[3]!;
    if (x2 <= x1 || y2 <= y1) return null;
    return NormalizedBox(x: x1, y: y1, width: x2 - x1, height: y2 - y1).clamped();
  }

  /// Each drawing's place in the reader's own order: just after the last
  /// line the reader wrote before it. Null for a drawing not found in the
  /// reader's text. Kept to the reader's order because a short line ("14.")
  /// can be placed at the wrong height on the page.
  static List<double?> _diagramOrder(String markdown, List<JsonMap> lines, Object? diagrams) {
    if (markdown.isEmpty) return const <double?>[];
    // Where each line's text sits in the reader's text, in order.
    final List<int> at = <int>[];
    int cursor = 0;
    for (final JsonMap line in lines) {
      final String text = (readRawString(line['text']) ?? '').trim();
      final int found = text.isEmpty ? -1 : markdown.indexOf(text.length > 30 ? text.substring(0, 30) : text, cursor);
      at.add(found);
      if (found >= 0) cursor = found + 1;
    }
    final List<double?> orders = <double?>[];
    int from = 0;
    for (final Object? raw in readList(diagrams)) {
      final String text = (readRawString(readMap(raw)?['text']) ?? '').trim();
      final String probe = text.length > 40 ? text.substring(0, 40) : text;
      final int found = probe.isEmpty ? -1 : markdown.indexOf(probe, from);
      if (found < 0) {
        orders.add(null);
        continue;
      }
      from = found + 1;
      int before = -1;
      for (int i = 0; i < at.length; i++) {
        if (at[i] >= 0 && at[i] < found) before = i;
      }
      orders.add(before + 0.5);
    }
    return orders;
  }

  /// Where an item at height [y] goes among lines whose tops are [tops]:
  /// just before the first line below it.
  static double _between(List<double> tops, double y) {
    for (int i = 0; i < tops.length; i++) {
      if (tops[i] > y) return i - 0.5;
    }
    return tops.length.toDouble();
  }

  /// The reader's text with the words it saw struck through put back in
  /// `~~ ~~`, as the student's crossing-out is part of the answer.
  static String _withStrikes(String text, List<Object?> spans) {
    final List<(int, int)> ranges = <(int, int)>[
      for (final Object? span in spans)
        if (readMap(span) case final JsonMap s)
          if ((readInt(s['start']), readInt(s['end'])) case (final int a, final int b) when a >= 0 && b <= text.length && a < b)
            (a, b),
    ]..sort(((int, int) a, (int, int) b) => b.$1.compareTo(a.$1));
    String out = text;
    for (final (int a, int b) in ranges) {
      out = '${out.substring(0, a)}~~${out.substring(a, b)}~~${out.substring(b)}';
    }
    return out;
  }

  /// The spelling check's flags, moved to where the words sit in [shown]
  /// (which may have `~~` put back in).
  static List<UncertainSpan> _misspellings(String raw, String shown, List<Object?> flags) {
    final List<UncertainSpan> spans = <UncertainSpan>[];
    int from = 0;
    for (final Object? flag in flags) {
      final JsonMap? f = readMap(flag);
      final int? start = readInt(f?['start']);
      final int? end = readInt(f?['end']);
      if (start == null || end == null || start < 0 || end > raw.length || start >= end) continue;
      final String word = raw.substring(start, end);
      int at = shown.indexOf(word, from);
      if (at < 0) at = shown.indexOf(word);
      if (at < 0) continue;
      spans.add(UncertainSpan(text: word, confidence: 0.5, start: at, end: at + word.length));
      from = at + word.length;
    }
    return spans;
  }

  /// The words in a flowchart's boxes: `A[Sensors] --> B[Processor]`.
  static List<String> _nodeLabels(String text) => <String>{
        for (final RegExpMatch m in RegExp(r'[\[\(\{]+"?([^\]\)\}"]+)"?[\]\)\}]+').allMatches(text))
          m.group(1)!.replaceAll(RegExp(r'<br\s*/?>'), ' ').trim(),
      }.where((String label) => label.isNotEmpty).toList();
}

class _Placed {
  const _Placed(this.order, this.region);

  final double order;
  final PageRegion region;
}
