import 'package:flutter_test/flutter_test.dart';

import 'package:exam_corrector/marking/stage_store.dart';
import 'package:exam_corrector/marking/exam/answer_key.dart';
import 'package:exam_corrector/services/review/teacher_work_store.dart';
import 'package:exam_corrector/state/correction_controller.dart';

import 'fakes.dart';

/// The AI's key as the pipeline saves it, written by [model].
JsonKey _aiKey(String model, {String point = 'Names the mitochondrion'}) => AnswerKey(entries: <String, AnswerKeyEntry>{
      'Q1': AnswerKeyEntry(
        questionId: 'Q1',
        maximum: 2,
        points: <AnswerKeyPoint>[AnswerKeyPoint(criterion: point, marks: 2)],
        model: model,
      ),
    }).toJson();

typedef JsonKey = Map<String, Object?>;

Future<void> _settle() async {
  for (int i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// A script with its paper chosen and the AI's key saved for the paper.
Future<CorrectionController> _class(StageStore store, {FakeMarker? marker}) async {
  final CorrectionController controller = fakeController(
    store: store,
    marker: marker,
    picker: FakeFilePicker(answerPath, questionPath),
  );
  await controller.chooseAnswerSheet();
  await controller.chooseQuestionPaper();
  await TeacherWorkStore(store).saveAnswerKey(controller.questionPaper!.contentHash, _aiKey('groq/openai/gpt-oss-120b'));
  return controller;
}

void main() {
  test("the AI's key says who wrote it and that it is not checked yet", () async {
    final CorrectionController controller = await _class(MemoryArtifactStore());
    await controller.startCorrection();
    await _settle();

    expect(controller.aiKeyStatus, (writer: 'Groq (openai/gpt-oss-120b)', checked: false));
  });

  test('checking the key is remembered for the paper', () async {
    final MemoryArtifactStore store = MemoryArtifactStore();
    final CorrectionController controller = await _class(store);
    await controller.startCorrection();
    await _settle();

    await controller.saveAnswerKeyEdits(const <String, String>{}, checked: true);
    expect(controller.aiKeyStatus?.checked, isTrue);
    expect(controller.statusMessage, 'Answer key checked.');
    expect(controller.scripts.any((MarkedScript s) => s.correctionsPending), isFalse,
        reason: 'checking alone changes no mark');

    final CorrectionController again = fakeController(store: store, picker: FakeFilePicker(questionPath));
    await again.chooseQuestionPaper();
    expect(again.aiKeyStatus?.checked, isTrue);
  });

  test('a key the AI writes again needs checking again', () async {
    final MemoryArtifactStore store = MemoryArtifactStore();
    final CorrectionController controller = await _class(store);
    await controller.startCorrection();
    await _settle();
    await controller.saveAnswerKeyEdits(const <String, String>{}, checked: true);

    await TeacherWorkStore(store)
        .saveAnswerKey(controller.questionPaper!.contentHash, _aiKey('groq/qwen/qwen3.8-27b', point: 'ATP'));
    await controller.chooseQuestionPaper();

    expect(controller.aiKeyStatus, (writer: 'Groq (qwen/qwen3.8-27b)', checked: false));
  });

  test("a key the teacher's corrections cover entirely needs no check", () async {
    final CorrectionController controller = await _class(MemoryArtifactStore());
    await controller.startCorrection();
    await _settle();

    await controller.saveAnswerKeyEdits(const <String, String>{'Q1': 'Mitochondria [2]'});
    expect(controller.aiKeyStatus, isNull);
  });

  test('a changed key asks the teacher to mark the script again', () async {
    final CorrectionController controller = await _class(MemoryArtifactStore());
    await controller.startCorrection();

    await controller.saveAnswerKeyEdits(const <String, String>{'Q1': 'Mitochondria [2]'});
    expect(controller.statusMessage, contains('Press Scan & mark to mark it again'));
    expect(controller.isProcessing, isFalse);
  });

}
