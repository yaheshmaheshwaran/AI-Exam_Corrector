import 'package:flutter_test/flutter_test.dart';

import 'package:exam_corrector/core/errors/app_exception.dart';
import 'package:exam_corrector/ai/model_request.dart';
import 'package:exam_corrector/marking/exam/answer_key.dart';

import '../marking_fakes.dart';

void main() {
  final List<AnswerKeyTask> tasks = <AnswerKeyTask>[
    AnswerKeyTask(question: question('11', text: 'Explain MQTT with a neat diagram.', marks: 13)),
    AnswerKeyTask(question: question('2', text: 'Define IoT.', marks: 2)),
  ];

  group('reading the answer key', () {
    test('matches each key to its question, however the model names it', () {
      final Map<String, AnswerKeyEntry> keys = ModelAnswerKeyEngine.parse(<String, Object?>{
        'keys': <Object?>[
          <String, Object?>{
            'question_id': '11',
            'points': <Object?>[
              <String, Object?>{'description': 'Publish–subscribe model', 'marks': 4, 'full_credit': 'Explained with the broker.'},
              <String, Object?>{'description': 'Architecture diagram', 'marks': 5, 'full_credit': 'Labelled.'},
              <String, Object?>{'description': 'QoS levels', 'marks': 4, 'full_credit': 'All three, explained.'},
            ],
            'expected_words': 320,
            'diagram_expected': true,
            'example_expected': false,
            'notes': '',
          },
          <String, Object?>{
            'question_id': 'Q 2',
            'points': <Object?>[
              <String, Object?>{'description': 'Network of connected devices', 'marks': 1, 'full_credit': ''},
            ],
            'expected_words': 30,
            'diagram_expected': false,
            'example_expected': false,
            'notes': '',
          },
          <String, Object?>{'question_id': '99', 'points': <Object?>[]},
        ],
      }, tasks);

      expect(keys.keys, <String>['Q11', 'Q2']);
      final AnswerKeyEntry long = keys['Q11']!;
      expect(long.expectedWords, 320);
      expect(long.text, contains('- Publish–subscribe model [4] — full credit: Explained with the broker.'));
      expect(long.text, contains('A full answer: about 320 words, a labelled diagram.'));
      // Worth 1 where the question is worth 2: scaled to add up.
      expect(keys['Q2']!.points.single.marks, 2);
    });

    test('the key remembers which model wrote it, without changing what the marker reads', () {
      final Map<String, AnswerKeyEntry> keys = ModelAnswerKeyEngine.parse(<String, Object?>{
        'keys': <Object?>[
          <String, Object?>{
            'question_id': '2',
            'points': <Object?>[
              <String, Object?>{'description': 'Network of connected devices', 'marks': 2, 'full_credit': ''},
            ],
          },
        ],
      }, tasks, model: 'gemini-3.6-flash');
      final AnswerKeyEntry entry = keys['Q2']!;
      expect(entry.model, 'gemini-3.6-flash');

      final AnswerKeyEntry restored = AnswerKeyEntry.fromJson(entry.toJson())!;
      expect(restored.model, 'gemini-3.6-flash');
      expect(restored.text, entry.text);
      expect(entry.text, isNot(contains('gemini')), reason: 'the marking cache keys on the text');
    });

    test("the teacher's key replaces the AI's, and may state a length", () {
      final AnswerKey key = AnswerKey(
        entries: <String, AnswerKeyEntry>{
          'Q11': const AnswerKeyEntry(questionId: 'Q11', maximum: 13, expectedWords: 320, points: <AnswerKeyPoint>[
            AnswerKeyPoint(criterion: 'MQTT', marks: 13),
          ]),
        },
        edits: const <String, String>{'Q11': 'My key. A full answer is about 250 words.'},
      );
      expect(key.textFor('Q11'), 'My key. A full answer is about 250 words.');
      expect(key.expectedWordsFor('Q11'), 250);
      expect(const AnswerKey(entries: <String, AnswerKeyEntry>{}).textFor('Q11'), isEmpty);
      final Map<String, AnswerKeyEntry> back = AnswerKey.entriesFromJson(key.toJson());
      expect(back['Q11']!.text, key.entries['Q11']!.text);
    });

    test('is asked for from the questions and the guidance alone', () {
      final String request = ModelAnswerKeyEngine.buildRequest(
        tasks,
        guidance: 'Q11: the diagram is essential.',
      );
      expect(request, contains('=== QUESTION Q11'));
      expect(request, contains('Maximum marks: 13'));
      expect(request, contains('the diagram is essential'));
      expect(ModelAnswerKeyEngine.systemPrompt, contains('You will not see any answers'));
    });
  });

  test('a key cut off at the output limit is asked for again in halves', () async {
    final FakeModelClient client = FakeModelClient((ModelRequest r, List<String> m) {
      final String text = r.parts.whereType<TextPart>().map((TextPart p) => p.text).join();
      final List<String> asked = RegExp(r'=== QUESTION (\w+)').allMatches(text).map((RegExpMatch x) => x.group(1)!).toList();
      if (asked.length > 1) return CorrectionException(r.truncationHint, truncated: true);
      return <String, Object?>{
        'keys': <Object?>[
          <String, Object?>{
            'question_id': asked.single,
            'points': <Object?>[
              <String, Object?>{'description': 'The point', 'marks': 2, 'full_credit': ''},
            ],
            'expected_words': 40,
            'diagram_expected': false,
            'example_expected': false,
            'notes': '',
          },
        ],
      };
    });

    final Map<String, AnswerKeyEntry> keys = await ModelAnswerKeyEngine(client, () => pipelineSettings)
        .prepare(tasks, guidance: '');

    expect(client.requests, hasLength(3), reason: 'both questions, then each alone');
    expect(keys.keys.toSet(), <String>{'Q11', 'Q2'});
  });
}
