import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'package:exam_corrector/ai/model_request.dart';
import 'package:exam_corrector/core/async/cancellation.dart';
import 'package:exam_corrector/core/errors/app_exception.dart';
import 'package:exam_corrector/domain/exam_assessment.dart';
import 'package:exam_corrector/domain/exam_document.dart';
import 'package:exam_corrector/domain/processing_job.dart';
import 'package:exam_corrector/domain/question_paper.dart';
import 'package:exam_corrector/marking/contracts.dart';
import 'package:exam_corrector/marking/exam/answer_key.dart';
import 'package:exam_corrector/marking/marking_pipeline.dart';
import 'package:exam_corrector/marking/script/pages.dart';
import 'package:exam_corrector/marking/stage_store.dart';
import 'package:exam_corrector/models/question_result.dart';

import 'marking_fakes.dart';

/// Two pages of plain JPEGs, without PDFium.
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

/// The paper: two questions of 2 marks, no printed scheme.
class _Paper implements QuestionPaperExtractor {
  int calls = 0;

  @override
  String get fingerprint => 'fake-paper';

  @override
  Future<QuestionPaper> extract(QuestionPaperSourceData source,
      {StageProgress? onProgress, CancellationToken? cancel}) async {
    calls++;
    return paperOf(<Question>[question('1'), question('2')]);
  }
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

/// The marker's verdict: Most for the one key point — 1.5 of 2 by the rules.
Map<String, Object?> _marked({String quote = 'sensors read data'}) => <String, Object?>{
      'understood': 'Sensors read data.',
      'points': <Object?>[
        <String, Object?>{'id': 'P1', 'level': 'most', 'quote': quote, 'reason': 'Names it.'},
      ],
      'feedback': 'Say what the data is used for.',
      'confidence': 0.9,
    };

String _text(ModelRequest request) => request.parts.whereType<TextPart>().map((TextPart p) => p.text).join('\n');

void main() {
  late Directory dir;
  late SelectedDocument script;
  late SelectedDocument paper;
  late _Paper paperReader;
  late FakeScriptReader reader;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('pipeline');
    script = await selected(dir, 'script.pdf', DocumentRole.answerSheet);
    paper = await selected(dir, 'paper.pdf', DocumentRole.questionPaper);
    paperReader = _Paper();
    reader = FakeScriptReader();
  });
  tearDown(() => dir.delete(recursive: true));

  /// A model answering each kind of request; [marking] decides the marks.
  FakeModelClient client({Object? Function(String text)? marking}) => FakeModelClient(
        (ModelRequest request, List<String> models) => switch (request.purpose) {
          'answer key' => _key(),
          'marking' => (marking ?? (String text) => _marked())(_text(request)),
          'checking marks' => <String, Object?>{'checks': <Object?>[]},
          _ => throw StateError('unexpected ${request.purpose}'),
        },
      );

  MarkingPipeline pipeline(FakeModelClient model) => MarkingPipeline(
        settings: () => pipelineSettings,
        store: StageStore(Directory('${dir.path}/cache')),
        client: model,
        renderer: _Renderer(),
        reader: (_) => reader,
        questionExtractor: paperReader,
      );

  int count(FakeModelClient model, String purpose) =>
      model.requests.where((ModelRequest r) => r.purpose == purpose).length;

  test('the key is written before marking, in one go, and kept for every script', () async {
    final FakeModelClient model = client();
    final MarkingPipeline p = pipeline(model);
    final ({AnswerKey key, QuestionPaper paper, List<String> warnings}) written = await p.writeAnswerKey(paper);
    expect(written.key.entries.keys, unorderedEquals(<String>['Q1', 'Q2']));
    expect(count(model, 'answer key'), 1);
    await p.writeAnswerKey(paper);
    expect(count(model, 'answer key'), 1, reason: 'written once per paper');
  });

  test('a script is read, mapped, keyed, marked and checked, stage by stage', () async {
    final FakeModelClient model = client();
    final List<ProcessingStage> seen = <ProcessingStage>[];
    final ExamAssessment assessment = await pipeline(model).run(
      answerSheet: script,
      questionPaper: paper,
      onUpdate: (ProcessingJob job) {
        if (seen.isEmpty || seen.last != job.stage) seen.add(job.stage);
      },
    );

    expect(assessment.result!.totalMarks, 3);
    expect(assessment.answers['Q1']!.pages, <int>[1]);
    expect(assessment.answers['Q2']!.pages, <int>[2]);
    expect(assessment.answers['Q2']!.text, contains('Answer to question 2'));
    expect(assessment.result!.questions.map((QuestionResult q) => q.model), everyElement('marker-model'));
    expect(seen, containsAllInOrder(ProcessingStage.pipeline));
    expect(assessment.job.overallFraction, 1);
    expect(reader.calls, 1);
    expect(count(model, 'answer key'), 1);
    expect(count(model, 'marking'), 2, reason: 'one request per answered question');
    expect(count(model, 'checking marks'), 1);
  });

  test('a second run reuses every stage and spends nothing', () async {
    await pipeline(client()).run(answerSheet: script, questionPaper: paper);
    final FakeModelClient again = client();
    final ExamAssessment assessment = await pipeline(again).run(answerSheet: script, questionPaper: paper);

    expect(again.requests.where((ModelRequest r) => r.purpose != 'checking marks'), isEmpty);
    expect(assessment.result!.totalMarks, 3);
    expect(reader.calls, 1, reason: 'pages read once');
    expect(assessment.job.reusedStages,
        containsAll(<ProcessingStage>[ProcessingStage.extractingQuestions, ProcessingStage.readingPages, ProcessingStage.marking]));
    expect(paperReader.calls, 1);
  });

  test('the answer key is written once and shared by every script of the paper', () async {
    await pipeline(client()).run(answerSheet: script, questionPaper: paper);
    final SelectedDocument other = await selected(dir, 'other.pdf', DocumentRole.answerSheet);
    final FakeModelClient model = client();
    await pipeline(model).run(answerSheet: other, questionPaper: paper);

    expect(count(model, 'answer key'), 0);
    expect(count(model, 'marking'), 2);
  });

  test('a marking failure keeps everything read, and marking again resumes there', () async {
    final ExamAssessment stopped = await pipeline(
      client(marking: (String text) => const CorrectionException('out of allowance', quotaExhausted: true)),
    ).run(answerSheet: script, questionPaper: paper);

    expect(stopped.result, isNull);
    expect(stopped.job.stage, ProcessingStage.failed);
    expect(stopped.job.failedStage, ProcessingStage.marking);
    expect(stopped.answers['Q1']!.isEmpty, isFalse);
    expect(stopped.warnings.last, contains('resumes where it stopped'));

    final ExamAssessment resumed = await pipeline(client()).run(answerSheet: script, questionPaper: paper);
    expect(reader.calls, 1, reason: 'the pages were kept');
    expect(resumed.result!.totalMarks, 3);
  });

  test("a teacher's correction of one reading re-marks only that question", () async {
    final ExamAssessment first = await pipeline(client()).run(answerSheet: script, questionPaper: paper);
    final String regionId = first.answers['Q2']!.textEvidence.single.regionId;

    final FakeModelClient model = client();
    final ExamAssessment corrected = await pipeline(model).run(
      answerSheet: script,
      questionPaper: paper,
      teacherTranscriptions: <String, String>{regionId: '2. Sensors read the temperature.'},
    );

    final ModelRequest marked = model.requests.singleWhere((ModelRequest r) => r.purpose == 'marking');
    expect(_text(marked), contains('Question 2'));
    expect(corrected.answers['Q2']!.text, contains('Sensors read the temperature.'));
  });

  test('reading only stops before the key and the marks', () async {
    final FakeModelClient model = client();
    final ExamAssessment assessment =
        await pipeline(model).run(answerSheet: script, questionPaper: paper, prepareOnly: true);

    expect(assessment.result, isNull);
    expect(assessment.answers['Q1']!.isEmpty, isFalse);
    expect(model.requests, isEmpty);
  });

  test('a cancelled run says so, and is saved as cancelled', () async {
    final CancellationToken cancel = CancellationToken()..cancel();
    final MarkingPipeline run = pipeline(client());

    await expectLater(
      run.run(answerSheet: script, questionPaper: paper, cancel: cancel),
      throwsA(isA<CancelledException>()),
    );
    expect((await run.lastJob(script, paper))!.stage, ProcessingStage.cancelled);
  });

  test('words the reader flagged become a suggested spelling deduction, never counted', () async {
    reader = FakeScriptReader(
      answer: (int n) => '$n. Answer to question $n: sensers reed data.',
      misspelt: const <String>['sensers', 'reed'],
    );
    final ExamAssessment assessment = await pipeline(
      client(marking: (String text) => _marked(quote: 'sensers reed data')),
    ).run(answerSheet: script, questionPaper: paper);

    final QuestionResult q1 = assessment.result!.questions.first;
    expect(q1.spelling, isNull, reason: 'a 2-mark question loses nothing for spelling');
    expect(assessment.result!.totalMarks, 3);
  });

  test("the judge of earlier marks ignores marks the teacher's key settled", () {
    QuestionResult by(String model) => QuestionResult(
          questionNumber: '1',
          questionId: 'Q1',
          maximumMarks: 1,
          awardedMarks: 1,
          studentAnswer: '',
          evaluation: '',
          model: model,
        );
    expect(MarkingPipeline.judgeOf(<QuestionResult>[by('model-b'), by('model-b'), by('model-a')]), 'model-b');
    expect(MarkingPipeline.judgeOf(<QuestionResult>[by('your answer key')]), isNull);
  });
}
