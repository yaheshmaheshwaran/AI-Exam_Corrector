import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'package:exam_corrector/ai/ai_settings.dart';
import 'package:exam_corrector/ai/model_request.dart';
import 'package:exam_corrector/ai/model_roles.dart';
import 'package:exam_corrector/ai/providers.dart';
import 'package:exam_corrector/core/async/cancellation.dart';
import 'package:exam_corrector/core/errors/app_exception.dart';
import 'package:exam_corrector/domain/exam_assessment.dart';
import 'package:exam_corrector/domain/evidence.dart';
import 'package:exam_corrector/domain/exam_document.dart';
import 'package:exam_corrector/domain/page_region.dart';
import 'package:exam_corrector/domain/question_paper.dart';
import 'package:exam_corrector/domain/student_answer.dart';
import 'package:exam_corrector/marking/contracts.dart';
import 'package:exam_corrector/marking/marking_pipeline.dart';
import 'package:exam_corrector/marking/marking_settings.dart';
import 'package:exam_corrector/marking/rubric/evidence_check.dart';
import 'package:exam_corrector/marking/rubric/rubric.dart';
import 'package:exam_corrector/marking/rubric/rubric_scorer.dart';
import 'package:exam_corrector/marking/rubric/strictness.dart';
import 'package:exam_corrector/marking/rubric/verdict.dart';
import 'package:exam_corrector/marking/script/checks/mark_checker.dart';
import 'package:exam_corrector/marking/script/marker/key_point_marker.dart';
import 'package:exam_corrector/marking/script/pages.dart';
import 'package:exam_corrector/marking/stage_store.dart';
import 'package:exam_corrector/models/question_result.dart';

import 'marking_fakes.dart';

/// A marker and a checker from different families, as in the app.
const MarkingSettings _settings = MarkingSettings(
  ai: AiSettings(
    providers: Providers(<String, ModelProvider>{}),
    roles: ModelRoles(
      prep: <String>['model-a'],
      marker: <String>['marker-model'],
      checker: <String>['checker-model'],
    ),
  ),
  uncertainBelow: 0.8,
  reviewThreshold: 0.5,
);

/// Two plain pages, without PDFium.
class _Renderer extends PageRenderer {
  @override
  Future<List<ExamPage>> render(
    String pdfPath, {
    required String documentId,
    required Directory folder,
    void Function(int done, int total)? onPage,
    CancellationToken? cancel,
  }) async {
    await folder.create(recursive: true);
    return <ExamPage>[
      for (int n = 1; n <= 2; n++)
        ExamPage(
          pageId: ExamPage.idFor(documentId, n),
          pageNumber: n,
          width: 100,
          height: 140,
          imagePath: (File('${folder.path}/page_$n.jpg')
                ..writeAsBytesSync(img.encodeJpg(img.Image(width: 100, height: 140))))
              .path,
        ),
    ];
  }
}

/// Two 2-mark questions, no printed scheme.
class _Paper implements QuestionPaperExtractor {
  @override
  String get fingerprint => 'fake-paper';

  @override
  Future<QuestionPaper> extract(QuestionPaperSourceData source,
          {StageProgress? onProgress, CancellationToken? cancel}) async =>
      paperOf(<Question>[question('1', text: 'What do sensors do?'), question('2', text: 'Define IoT.')]);
}

Map<String, Object?> _key() => <String, Object?>{
      'keys': <Object?>[
        for (final String id in <String>['Q1', 'Q2'])
          <String, Object?>{
            'question_id': id,
            'points': <Object?>[
              <String, Object?>{'description': 'Names what sensors do', 'marks': 2},
            ],
          },
      ],
    };

/// The marker's verdict: [level] for the one key point, and any [extras].
Map<String, Object?> _judged(String level, {String quote = 'sensors read data', List<Object?> extras = const <Object?>[]}) =>
    <String, Object?>{
      'understood': 'Sensors read data.',
      'points': <Object?>[
        <String, Object?>{'id': 'P1', 'level': level, 'quote': quote, 'reason': 'Names it, explains little.'},
      ],
      'extras': extras,
      'wrong': <Object?>[],
      'feedback': 'Say what the data is used for.',
      'confidence': 0.9,
    };

String _text(ModelRequest request) => request.parts.whereType<TextPart>().map((TextPart p) => p.text).join('\n');

void main() {
  late Directory dir;
  late SelectedDocument script;
  late SelectedDocument paper;
  late FakeScriptReader reader;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('keypoint');
    script = await selected(dir, 'Ravi_Kumar_7376221CS101.pdf', DocumentRole.answerSheet);
    paper = await selected(dir, 'paper.pdf', DocumentRole.questionPaper);
    reader = FakeScriptReader();
  });
  tearDown(() => dir.delete(recursive: true));

  /// [mark] gives the marker's verdict for a question (its text, and whether
  /// it is being asked again); [check] the checker's level for a question
  /// ID, or an error for the whole check; [valid] its word on extras.
  FakeModelClient client({
    Map<String, Object?> Function(String text, bool again)? mark,
    Object? Function(String questionId)? check,
    bool valid = true,
  }) =>
      FakeModelClient((ModelRequest request, List<String> models) {
        switch (request.purpose) {
          case 'answer key':
            return _key();
          case 'marking':
            final String text = _text(request);
            return (mark ?? (String t, bool a) => _judged('most'))(text, text.contains('second examiner judged'));
          case 'checking marks':
            final String text = _text(request);
            final List<String> ids = <String>[
              for (final RegExpMatch m in RegExp(r'Question ID (Q\d+)').allMatches(text)) m.group(1)!,
            ];
            final Object? first = check?.call(ids.first);
            if (first is AppException) return first;
            return <String, Object?>{
              'checks': <Object?>[
                for (final String id in ids)
                  <String, Object?>{
                    'question': id,
                    'points': <Object?>[
                      <String, Object?>{'id': 'P1', 'level': check == null ? 'most' : check(id), 'reason': 'Partly.'},
                    ],
                    'extras': <Object?>[
                      <String, Object?>{'n': 1, 'valid': valid, 'reason': valid ? 'Correct.' : 'Not relevant.'},
                    ],
                  },
              ],
            };
        }
        throw StateError('unexpected ${request.purpose}');
      });

  MarkingPipeline pipeline(FakeModelClient model) => MarkingPipeline(
        settings: () => _settings,
        store: StageStore(Directory('${dir.path}/cache')),
        client: model,
        renderer: _Renderer(),
        reader: (_) => reader,
        questionExtractor: _Paper(),
        marker: KeyPointMarker(model, () => _settings),
        checker: MarkChecker(model, () => _settings),
      );

  List<ModelRequest> of(FakeModelClient model, String purpose) =>
      model.requests.where((ModelRequest r) => r.purpose == purpose).toList();

  test('the AI judges a level with a quote; the rules give the marks; agreed marks stand', () async {
    final FakeModelClient model = client();
    final ExamAssessment assessment = await pipeline(model).run(answerSheet: script, questionPaper: paper);

    expect(assessment.result!.totalMarks, 3, reason: 'Most of 2 is 1.5, twice');
    expect(of(model, 'marking'), hasLength(2), reason: 'one request per answered question');
    expect(of(model, 'checking marks'), hasLength(1));
    final QuestionResult q1 = assessment.result!.questions.first;
    expect(q1.model, 'marker-model');
    expect(q1.markingPoints.single.level, 'most');
    expect(q1.markingPoints.single.marks, 1.5);
    expect(q1.markingPoints.single.note, 'sensors read data', reason: "the student's own words");
    expect(q1.evaluation, contains('Say what the data is used for.'));
    expect(q1.check!.outcome, CheckOutcome.agreed);
    expect(q1.check!.model, 'checker-model');
  });

  test('no request names the student or carries a page image', () async {
    final FakeModelClient model = client();
    await pipeline(model).run(answerSheet: script, questionPaper: paper);

    for (final ModelRequest request in <ModelRequest>[...of(model, 'marking'), ...of(model, 'checking marks')]) {
      expect(request.imageCount, 0);
      expect(request.parts.every((ContentPart p) => p is TextPart), isTrue);
      final String text = '${request.systemInstruction}\n${_text(request)}';
      expect(text, isNot(contains('Ravi')));
      expect(text, isNot(contains('7376221CS101')));
      expect(text, isNot(contains(dir.path)));
    }
    final String first = _text(of(model, 'marking').first);
    expect(first, contains('What do sensors do?'));
    expect(first, contains('P1 (2 marks): Names what sensors do'));
    expect(first, contains('Answer to question 1'));
  });

  test('a point judged differently goes back to the marker once; still apart, the teacher decides', () async {
    final FakeModelClient model = client(
      mark: (String text, bool again) => _judged('full'),
      check: (String id) => id == 'Q2' ? 'none' : 'full',
    );
    final ExamAssessment assessment = await pipeline(model).run(answerSheet: script, questionPaper: paper);

    expect(of(model, 'marking'), hasLength(3), reason: 'Q2 looked at once more');
    expect(_text(of(model, 'marking').last), contains('P1 (2 marks, "Names what sensors do"): they judged None'));
    final QuestionResult q2 = assessment.result!.questions.last;
    expect(q2.awardedMarks, 2, reason: "the marker's level stands");
    expect(q2.check!.outcome, CheckOutcome.disagree);
    expect(q2.check!.checkerMarks, 0);
    expect(q2.check!.disputed, <String>['P1']);
    expect(q2.needsReview, isTrue);
    expect(q2.reviewReasons.last, startsWith('Check — the marker and the checker still judge P1 differently'));
    expect(assessment.result!.questions.first.check!.outcome, CheckOutcome.agreed);
  });

  test('a marker that looks again and agrees settles it', () async {
    final FakeModelClient model = client(
      mark: (String text, bool again) => _judged(again ? 'none' : 'full'),
      check: (String id) => id == 'Q2' ? 'none' : 'full',
    );
    final ExamAssessment assessment = await pipeline(model).run(answerSheet: script, questionPaper: paper);

    final QuestionResult q2 = assessment.result!.questions.last;
    expect(q2.awardedMarks, 0);
    expect(q2.check!.outcome, CheckOutcome.remarked);
    expect(q2.check!.markerFirst, 2);
    expect(q2.reviewReasons.where((String r) => r.startsWith('Check —')), isEmpty);
  });

  test('neighbouring levels on a 2-mark point are a dispute; on a 1-mark point they are not', () {
    const Rubric rubric = Rubric(
      points: <RubricPoint>[
        RubricPoint(id: 'P1', text: 'a', marks: 1),
        RubricPoint(id: 'P2', text: 'b', marks: 2),
      ],
      maximum: 3,
    );
    final QuestionVerdict marker = QuestionVerdict.fromMarker(<String, Object?>{
      'points': <Object?>[
        <String, Object?>{'id': 'P1', 'level': 'full', 'quote': 'x'},
        <String, Object?>{'id': 'P2', 'level': 'full', 'quote': 'y'},
      ],
    }, rubric);
    final CheckerView checker = (
      points: <String, ({PointLevel level, String reason})>{
        'P1': (level: PointLevel.most, reason: ''),
        'P2': (level: PointLevel.most, reason: ''),
      },
      extras: const <int, ({bool valid, String reason})>{},
      model: 'checker-model',
    );
    expect(MarkChecker.disputes(rubric, marker, checker), <String>['P2']);
  });

  test('identical answers on another script get the same result, with no request', () async {
    await pipeline(client()).run(answerSheet: script, questionPaper: paper);
    final SelectedDocument other = await selected(dir, 'other.pdf', DocumentRole.answerSheet);
    final FakeModelClient again = client(mark: (String t, bool a) => _judged('none'));
    final ExamAssessment assessment = await pipeline(again).run(answerSheet: other, questionPaper: paper);

    expect(of(again, 'marking'), isEmpty);
    expect(of(again, 'checking marks'), isEmpty);
    expect(assessment.result!.totalMarks, 3);
    expect(assessment.result!.questions.first.check!.outcome, CheckOutcome.agreed);
  });

  test('each mode is marked once; going back to a mode marked before spends nothing', () async {
    final FakeModelClient medium = client();
    await pipeline(medium).run(answerSheet: script, questionPaper: paper);
    expect(_text(of(medium, 'marking').first), contains('MARKING STANDARD: MEDIUM'));

    final FakeModelClient hard = client();
    final ExamAssessment strict =
        await pipeline(hard).run(answerSheet: script, questionPaper: paper, strictness: MarkingStrictness.hard);
    expect(of(hard, 'marking'), hasLength(2), reason: 'Hard is judged afresh');
    expect(_text(of(hard, 'marking').first), contains('MARKING STANDARD: HARD'));
    expect(_text(of(hard, 'checking marks').first), contains('MARKING STANDARD: HARD'));
    expect(strict.result!.strictness, 'hard');
    expect(strict.result!.totalMarks, 2, reason: 'Most is 62.5% of 2 in Hard: 1.25, rounded down to 1, twice');

    final FakeModelClient back = client();
    final ExamAssessment again = await pipeline(back).run(answerSheet: script, questionPaper: paper);
    expect(back.requests, isEmpty);
    expect(again.result!.totalMarks, 3);
  });

  test('checked marks are kept: a second run spends nothing', () async {
    await pipeline(client()).run(answerSheet: script, questionPaper: paper);
    final FakeModelClient again = client();
    final ExamAssessment assessment = await pipeline(again).run(answerSheet: script, questionPaper: paper);

    expect(again.requests, isEmpty);
    expect(assessment.result!.questions.every((QuestionResult q) => q.check != null), isTrue);
  });

  test('a checker that fails leaves the marks, unchecked, and says so', () async {
    final FakeModelClient model = client(
      check: (String id) => const CorrectionException('Too many requests.', transient: true),
    );
    final ExamAssessment assessment = await pipeline(model).run(answerSheet: script, questionPaper: paper);

    expect(assessment.result!.totalMarks, 3);
    expect(assessment.result!.questions.every((QuestionResult q) => q.check == null), isTrue);
    expect(assessment.warnings.join(' '), contains('not checked by a second model'));
  });

  test("a level the student's words do not show earns nothing, and the teacher is told", () async {
    final FakeModelClient model = client(
      mark: (String t, bool a) => _judged('full', quote: 'magnets levitate the train'),
      check: (String id) => 'none',
    );
    final ExamAssessment assessment = await pipeline(model).run(answerSheet: script, questionPaper: paper);

    final QuestionResult q1 = assessment.result!.questions.first;
    expect(q1.awardedMarks, 0);
    expect(q1.markingPoints.single.level, 'none');
    expect(q1.needsReview, isTrue);
    expect(q1.reviewReasons.first, contains('are not in the answer'));
  });

  test('a correct point outside the key fills what the key point left — once the checker agrees', () async {
    final List<Object?> extra = <Object?>[
      <String, Object?>{'text': 'Sensors turn a quantity into data', 'level': 'full', 'quote': 'sensors read data'},
    ];
    final ExamAssessment credited = await pipeline(client(
      mark: (String t, bool a) => _judged('some', extras: extra),
      check: (String id) => 'some',
    )).run(answerSheet: script, questionPaper: paper);
    final QuestionResult q1 = credited.result!.questions.first;
    expect(q1.awardedMarks, 2, reason: 'Some of 2 is 1; the extra fills the other 1');
    expect(q1.markingPoints.last.extra, isTrue);
    expect(q1.reviewReasons.join(' '), contains('Credited outside the key'));

    await Directory('${dir.path}/cache').delete(recursive: true);
    final ExamAssessment rejected = await pipeline(client(
      mark: (String t, bool a) => _judged('some', extras: extra),
      check: (String id) => 'some',
      valid: false,
    )).run(answerSheet: script, questionPaper: paper);
    expect(rejected.result!.questions.first.awardedMarks, 1);
  });

  test('an answer that only repeats the question earns nothing, with no request', () async {
    reader = FakeScriptReader(answer: (int n) => n == 1 ? '1. What do sensors do?' : '$n. Answer to question $n: sensors read data.');
    final FakeModelClient model = client();
    final ExamAssessment assessment = await pipeline(model).run(answerSheet: script, questionPaper: paper);

    final QuestionResult q1 = assessment.result!.questions.first;
    expect(q1.awardedMarks, 0);
    expect(q1.model, RubricScorer.copiedBy);
    expect(of(model, 'marking'), hasLength(1));
  });

  group('the rubric', () {
    test("is read from the key's lines; prose is one point worth the question", () {
      final Rubric key = Rubric.parse(
        '- Publish/subscribe model [3] — full credit: names broker, topics\n- Broker [3]\nNote: any order.',
        6,
      );
      expect(key.points.map((RubricPoint p) => p.id), <String>['P1', 'P2']);
      expect(key.points.first.fullCredit, 'names broker, topics');
      expect(key.notes, 'Note: any order.');
      expect(key.scaled, isFalse);

      final Rubric prose = Rubric.parse('MQTT is a publish/subscribe protocol using a broker.', 6);
      expect(prose.points.single.marks, 6);

      final Rubric off = Rubric.parse('- A [2]\n- B [2]', 6);
      expect(off.scaled, isTrue);
      expect(off.points.first.marks, 3);
    });
  });

  group('the rules', () {
    MarkingTask task({String text = 'MQTT is a ~~http~~ publsh subscribe protocol with a broker.'}) => MarkingTask(
          question: question('23a', marks: 6, text: 'Explain MQTT.'),
          answer: StudentAnswer(
            questionId: 'Q23a',
            pages: const <int>[9],
            regionIds: const <String>['r1'],
            textEvidence: <TextEvidenceItem>[
              TextEvidenceItem(
                regionId: 'r1',
                pageNumber: 9,
                type: RegionType.handwrittenAnswer,
                text: text,
                rawText: text,
                confidence: 0.9,
                source: ReadingSource.ocrServer,
              ),
            ],
            answerConfidence: 0.9,
            alignmentConfidence: 1,
          ),
          answerKey: '- Publish/subscribe [3]\n- Broker [2]\n- QoS levels [1]',
        );

    QuestionResult scored(Map<String, String> levels, {List<ExtraVerdict> extras = const <ExtraVerdict>[]}) {
      final Rubric rubric = KeyPointMarker.rubricFor(task());
      return RubricScorer.score(
        task: task(),
        rubric: rubric,
        verdict: QuestionVerdict(
          points: <String, PointVerdict>{
            for (final MapEntry<String, String> e in levels.entries)
              e.key: PointVerdict(id: e.key, level: PointLevel.fromWire(e.value)!, quote: 'publsh subscribe'),
          },
          extras: extras,
        ),
        model: 'm',
        reviewThreshold: 0.5,
      );
    }

    test('levels are fixed shares of each point, and the question is rounded to a half mark', () {
      // 3 × ¾ + 2 × ½ + 1 × 0 = 3.25 → 3.5.
      final QuestionResult result = scored(<String, String>{'P1': 'most', 'P2': 'some', 'P3': 'none'});
      expect(result.markingPoints.map((MarkingPoint p) => p.marks), <double>[2.25, 1, 0]);
      expect(result.awardedMarks, 3.5);
      expect(result.adjustments.single, contains('3.25 rounded to the nearest half mark: 3.5'));
      expect(RubricScorer.roundToHalf(0.3), 0.5);
      expect(RubricScorer.roundToHalf(1.2), 1);
    });

    test('extras fill the largest gap and never pass the maximum', () {
      final QuestionResult result = scored(
        <String, String>{'P1': 'full', 'P2': 'none', 'P3': 'full'},
        extras: const <ExtraVerdict>[
          ExtraVerdict(text: 'Lightweight for IoT', level: PointLevel.full, quote: 'MQTT is a', confirmed: true),
          ExtraVerdict(text: 'Runs over TCP', level: PointLevel.full, quote: 'protocol with a broker', confirmed: true),
        ],
      );
      expect(result.awardedMarks, 6);
      expect(result.markingPoints.where((MarkingPoint p) => p.extra).map((MarkingPoint p) => p.marks), <double>[2]);
    });

    test('quotes are found despite spacing and case, but not in crossed-out words', () {
      expect(EvidenceCheck.quoteFound('PUBLSH  subscribe', 'MQTT is a publsh subscribe protocol.'), isTrue);
      expect(EvidenceCheck.quoteFound('MQTT ... broker', 'MQTT is a protocol with a broker.'), isTrue);
      expect(EvidenceCheck.quoteFound('http', 'MQTT is a ~~http~~ protocol.'), isFalse);
      expect(EvidenceCheck.quoteFound('', 'anything'), isFalse);
      // A diagram as the reader writes it; the quote joins its boxes.
      expect(
        EvidenceCheck.quoteFound(
          'Sensor<br>(Checks for darkness)] --> B[Processor<br>(Checks the info given)] --> C[Actuator]',
          'graph TD\n    A[Sensor<br>(Checks for darkness)] --> B[Processor<br>(Checks the info given)]\n    B --> C[Actuator]',
        ),
        isTrue,
      );
    });

    test("the prompt holds the question, the points and the student's own text", () {
      final String text = KeyPointMarker.prompt(task(), KeyPointMarker.rubricFor(task()));
      expect(text, contains('Question 23(a) (6 marks): Explain MQTT.'));
      expect(text, contains('P1 (3 marks): Publish/subscribe'));
      expect(text, contains('~~http~~ publsh subscribe'));
      expect(text, isNot(contains('second examiner')));
    });
  });

  group('spelling suggestion', () {
    test('at most a sixth of the marks, rounded down to a half', () {
      expect(SpellingSuggestion.maximumFor(12), 2);
      expect(SpellingSuggestion.maximumFor(6), 1);
      expect(SpellingSuggestion.maximumFor(2), 0);
      expect(SpellingSuggestion.maximumFor(1), 0);
    });

    test('scaled by how many words are misspelt; nothing on small questions', () {
      List<String> words(int n) => List<String>.generate(n, (int i) => 'w$i');
      expect(SpellingSuggestion.suggest(words(1), 12)!.deduction, 0.5);
      expect(SpellingSuggestion.suggest(words(4), 12)!.deduction, 1);
      expect(SpellingSuggestion.suggest(words(8), 12)!.deduction, 2);
      expect(SpellingSuggestion.suggest(words(4), 6)!.deduction, 0.5);
      expect(SpellingSuggestion.suggest(words(8), 6)!.deduction, 1);
      expect(SpellingSuggestion.suggest(words(8), 2), isNull);
      expect(SpellingSuggestion.suggest(const <String>[], 12), isNull);
    });
  });
}

