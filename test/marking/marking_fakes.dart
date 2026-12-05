import 'dart:io';

import 'package:exam_corrector/ai/ai_settings.dart';
import 'package:exam_corrector/ai/model_roles.dart';
import 'package:exam_corrector/ai/providers.dart';
import 'package:exam_corrector/marking/marking_settings.dart';

import 'package:exam_corrector/core/async/cancellation.dart';
import 'package:exam_corrector/core/errors/app_exception.dart';
import 'package:exam_corrector/domain/evidence.dart';
import 'package:exam_corrector/domain/exam_document.dart';
import 'package:exam_corrector/domain/geometry.dart';
import 'package:exam_corrector/domain/page_region.dart';
import 'package:exam_corrector/domain/question_label.dart';
import 'package:exam_corrector/domain/question_paper.dart';
import 'package:exam_corrector/models/question_result.dart';
import 'package:exam_corrector/ai/model_request.dart';
import 'package:exam_corrector/marking/script/script_reader.dart';

/// Settings for tests: a key writer, a marker and a checker of another
/// family, no real providers.
const MarkingSettings pipelineSettings = MarkingSettings(
  ai: AiSettings(
    providers: Providers(<String, ModelProvider>{}),
    roles: ModelRoles(
      prep: <String>['model-a'],
      marker: <String>['marker-model'],
      checker: <String>['checker-model'],
    ),
  ),
  uncertainBelow: 0.8,
  reviewThreshold: 0.7,
);

const String docId = 'doc';

ExamPage page(
  int number, {
  List<PageRegion> regions = const <PageRegion>[],
  bool blank = false,
  String? image,
}) =>
    ExamPage(
      pageId: ExamPage.idFor(docId, number),
      pageNumber: number,
      width: 1000,
      height: 1400,
      imagePath: image ?? '/pages/page_$number.png',
      isBlank: blank,
      regions: regions,
    );

PageRegion region(
  String id, {
  int page = 1,
  RegionType type = RegionType.handwrittenAnswer,
  int order = 0,
  double y = 0.1,
  double confidence = 0.8,
  String? label,
  String? text,
  String? parent,
  List<NormalizedBox> lines = const <NormalizedBox>[],
}) =>
    PageRegion(
      regionId: id,
      pageId: ExamPage.idFor(docId, page),
      pageNumber: page,
      type: type,
      box: NormalizedBox(x: 0.1, y: y, width: 0.8, height: 0.05),
      confidence: confidence,
      readingOrder: order,
      detectedLabel: label,
      detectedText: text,
      parentRegionId: parent,
      cropPath: '/crops/$id.png',
      lineBoxes: lines,
    );

HandwritingEvidence reading(
  String regionId,
  String text, {
  double confidence = 0.95,
  ReadingSource source = ReadingSource.vision,
  List<UncertainSpan> spans = const <UncertainSpan>[],
  List<RecognizedLine> lines = const <RecognizedLine>[],
}) =>
    HandwritingEvidence(
      regionId: regionId,
      readings: <HandwritingReading>[
        HandwritingReading(
          source: source,
          text: text,
          confidence: confidence,
          uncertainSpans: spans,
          lines: lines,
        ),
      ],
    );

ExamDocument document(List<ExamPage> pages,
        {DocumentSource source = DocumentSource.scanned}) =>
    ExamDocument(
      documentId: docId,
      role: DocumentRole.answerSheet,
      filePath: '/papers/answers.pdf',
      fileName: 'answers.pdf',
      source: source,
      pages: pages,
    );

Question question(
  String label, {
  double? marks = 2,
  String text = 'Explain something.',
  String? section,
  List<Question> parts = const <Question>[],
}) =>
    Question(
      label: QuestionLabel.parse(label)!,
      questionText: text,
      maximumMarks: marks,
      marksStated: marks != null,
      sectionId: section,
      subQuestions: parts,
    );

QuestionPaper paperOf(List<Question> questions) =>
    QuestionPaper(documentId: 'paper', questions: questions);

/// A model client that answers each request with a handler, and records it.
class FakeModelClient implements ModelClient {
  FakeModelClient(this.handler, {this.available = true});

  final Object? Function(ModelRequest request, List<String> models) handler;
  bool available;
  final List<ModelRequest> requests = <ModelRequest>[];

  @override
  bool get isAvailable => available;

  @override
  Future<ModelResponse> requestJson(
    ModelRequest request, {
    required List<String> models,
    void Function(String message)? onProgress,
    CancellationToken? cancel,
  }) async {
    cancel?.throwIfCancelled();
    requests.add(request);
    final Object? payload = handler(request, models);
    if (payload is AppException) throw payload;
    return ModelResponse(payload: payload, model: models.first);
  }
}

/// A selected document pointing at a real temporary file.
Future<SelectedDocument> selected(
  Directory dir,
  String name,
  DocumentRole role, {
  DocumentSource source = DocumentSource.scanned,
  String? hash,
}) async {
  final File file = File('${dir.path}/$name');
  await file.writeAsString('%PDF-1.4 $name');
  return SelectedDocument(
    role: role,
    filePath: file.path,
    fileName: name,
    contentHash: hash ?? name.replaceAll('.', '_'),
    byteCount: 10,
    pageCount: 1,
    source: source,
  );
}

MarkingPoint point(String criterion, double marks, {double? available}) =>
    MarkingPoint(
      criterion: criterion,
      satisfied: marks > 0,
      marks: marks,
      marksAvailable: available ?? marks,
    );

/// The OCR server, faked: page n holds one answer, to question n, as the
/// server reads it — label first, then the writing.
class FakeScriptReader implements ScriptReader {
  FakeScriptReader({this.answer = _answer, this.misspelt = const <String>[]});

  /// The text read on page [number].
  final String Function(int number) answer;

  /// Words flagged as possibly misspelt on every page.
  final List<String> misspelt;

  int calls = 0;

  static String _answer(int number) => '$number. Answer to question $number: sensors read data.';

  @override
  String get fingerprint => 'fake-ocr';

  @override
  Future<PageReadout> read(
    List<ExamPage> pages, {
    required Directory cropFolder,
    void Function(String message)? onProgress,
    CancellationToken? cancel,
  }) async {
    calls++;
    cancel?.throwIfCancelled();
    final Map<String, HandwritingEvidence> handwriting = <String, HandwritingEvidence>{};
    final List<ExamPage> read = <ExamPage>[];
    for (final ExamPage page in pages) {
      final String id = '${page.pageId}:r0';
      final String text = answer(page.pageNumber);
      read.add(page.copyWith(regions: <PageRegion>[
        PageRegion(
          regionId: id,
          pageId: page.pageId,
          pageNumber: page.pageNumber,
          type: RegionType.handwrittenAnswer,
          box: const NormalizedBox(x: 0.1, y: 0.1, width: 0.8, height: 0.2),
          confidence: 0.95,
          readingOrder: 0,
          origin: RegionOrigin.vision,
          detectedText: text,
        ),
      ]));
      handwriting[id] = HandwritingEvidence(
        regionId: id,
        readings: <HandwritingReading>[
          HandwritingReading(
            source: ReadingSource.ocrServer,
            text: text,
            confidence: 0.95,
            uncertainSpans: <UncertainSpan>[
              for (final String word in misspelt)
                if (text.contains(word))
                  UncertainSpan(text: word, confidence: 0.5, start: text.indexOf(word), end: text.indexOf(word) + word.length),
            ],
          ),
        ],
      );
    }
    return PageReadout(
      pages: read,
      handwriting: handwriting,
      visuals: const <String, VisualEvidence>{},
      models: <int, String>{for (final ExamPage page in pages) page.pageNumber: 'fake-ocr'},
    );
  }
}
