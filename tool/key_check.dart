// Writes the answer key for a question paper's written questions with one
// model, and prints it with the time taken. Nothing about any student is sent.
//
//   KEY_MODEL=nvidia/mistralai/mistral-large-4-1t-a52b flutter test tool/key_check.dart
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:exam_corrector/ai/ai_settings.dart';
import 'package:exam_corrector/ai/llm_client.dart';
import 'package:exam_corrector/ai/model_roles.dart';
import 'package:exam_corrector/domain/question_paper.dart';
import 'package:exam_corrector/marking/document_reader.dart';
import 'package:exam_corrector/marking/exam/answer_key.dart';
import 'package:exam_corrector/marking/exam/question_paper/table_paper_parser.dart';
import 'package:exam_corrector/marking/marking_settings.dart';

void main() {

  test('answer key', () async {
    final String paperPath = Platform.environment['EXAM_CORRECTOR_PDF'] ?? 'user_inputs/qus/IoT Question Paper-3.pdf';
    final String model = Platform.environment['KEY_MODEL'] ?? 'nvidia/mistralai/mistral-large-4-1t-a52b';
    final List<String> only = (Platform.environment['KEY_QUESTIONS'] ?? 'Q11,Q14,Q21b').split(',');
    final QuestionPaper paper =
        const TablePaperParser().parse((await const DocumentReader().textIfPresent(paperPath))!, documentId: 'paper')!;
    final AiSettings ai = (await AiSettings.load()).copyWith(
      roles: ModelRoles.defaults.withChain(ModelRole.prep, <String>[model]),
    );
    final MarkingSettings settings = MarkingSettings(ai: ai);
    final ModelAnswerKeyEngine engine = ModelAnswerKeyEngine(LlmClient(() => ai), () => settings);
    final List<AnswerKeyTask> tasks = <AnswerKeyTask>[
      for (final Question q in paper.markable)
        if (only.contains(q.questionId) && (q.maximumMarks ?? 0) > 1)
          AnswerKeyTask(question: q, section: paper.section(q.sectionId)),
    ];
    final Stopwatch clock = Stopwatch()..start();
    final Map<String, AnswerKeyEntry> key = await engine.prepare(
      tasks,
      guidance: '',
    );
    stdout.writeln('model $model: ${key.length} of ${tasks.length} keys in ${clock.elapsed.inSeconds} s');
    for (final AnswerKeyTask t in tasks) {
      final AnswerKeyEntry? e = key[t.question.questionId];
      stdout.writeln('\n== ${t.question.displayNumber} (${t.question.maximumMarks} marks) ${e == null ? 'NO KEY' : ''}');
      if (e != null) stdout.writeln(e.text);
    }
  }, timeout: const Timeout(Duration(minutes: 20)));
}
