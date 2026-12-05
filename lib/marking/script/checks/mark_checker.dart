import 'package:exam_corrector/ai/model_request.dart';
import 'package:exam_corrector/ai/model_roles.dart';
import 'package:exam_corrector/core/async/cancellation.dart';
import 'package:exam_corrector/core/utils/marks_format.dart';
import 'package:exam_corrector/domain/json_read.dart';
import 'package:exam_corrector/marking/contracts.dart';
import 'package:exam_corrector/marking/marking_settings.dart';
import 'package:exam_corrector/marking/rubric/rubric.dart';
import 'package:exam_corrector/marking/rubric/verdict.dart';
import 'package:exam_corrector/marking/script/marker/key_point_marker.dart';
import 'package:exam_corrector/models/question_result.dart';

/// One question the checker looks at: the task the marker had and what it
/// made of it.
typedef CheckItem = ({MarkingTask task, QuestionResult result});

/// What the checker judged for one question, on its own: a level per key
/// point, and whether each of the marker's extra points is correct.
typedef CheckerView = ({
  Map<String, ({PointLevel level, String reason})> points,
  Map<int, ({bool valid, String reason})> extras,
  String model,
});

/// The user's agent 4: a second model, from another family, judges the same
/// key points independently — it is not shown the marker's levels — and
/// confirms or rejects the correct points the marker found outside the key.
///
/// Anonymised like the marker: question, key points, answer text and the
/// marker's extra points — nothing that names the student, no image, no
/// examiner mark.
class MarkChecker {
  MarkChecker(this._client, this._settingsProvider, {this.charactersPerRequest = 9000});

  final ModelClient _client;
  final MarkingSettings Function() _settingsProvider;

  /// About how much text one request carries: Groq's free tier allows a model
  /// 6,000–8,000 tokens a minute, and a request larger than that is refused
  /// outright, so a script is checked a few questions at a time.
  final int charactersPerRequest;

  static const String version = 'mark-check:v3';

  /// Whether a checker is set.
  bool get isSet => _settingsProvider().chain(ModelRole.checker).isNotEmpty;

  /// The points marker and checker judge differently enough to look again:
  /// any different level, except neighbouring levels on a point worth a
  /// mark or less.
  static List<String> disputes(Rubric rubric, QuestionVerdict marker, CheckerView checker) => <String>[
        for (final RubricPoint p in rubric.points)
          if ((marker.points[p.id]?.level, checker.points[p.id]?.level)
              case (final PointLevel m, final PointLevel c) when m != c && !(m.stepsFrom(c) == 1 && p.marks <= 1))
            p.id,
      ];

  /// The checker's judgement of each of [items], by question ID. A question
  /// the checker did not answer is left out.
  Future<Map<String, CheckerView>> check(
    List<CheckItem> items, {
    StageProgress? onProgress,
    CancellationToken? cancel,
  }) async {
    final List<String> models = _settingsProvider().chain(ModelRole.checker);
    if (models.isEmpty || items.isEmpty) return const <String, CheckerView>{};
    final List<List<CheckItem>> batches = _batches(items);
    final Map<String, CheckerView> views = <String, CheckerView>{};
    for (int index = 0; index < batches.length; index++) {
      cancel?.throwIfCancelled();
      final List<CheckItem> batch = batches[index];
      onProgress?.call('Checking the marks (${index + 1} of ${batches.length})…', index / batches.length);
      final ModelResponse response = await _client.requestJson(
        ModelRequest(
          purpose: 'checking marks',
          systemInstruction: systemPrompt,
          parts: <ContentPart>[TextPart(prompt(batch))],
          schema: schema,
          maxTokens: 4000,
          truncationHint: 'The check was cut short because it exceeded the output limit.',
          refusalMessage: 'The AI declined to check these marks.',
        ),
        models: models,
        onProgress: (String message) => onProgress?.call(message, index / batches.length),
        cancel: cancel,
      );
      for (final JsonMap raw in readObjects(readMap(response.payload)?['checks'], (JsonMap m) => m)) {
        final String? id = _resolve(readString(raw['question']) ?? '', batch);
        if (id == null) continue;
        views[id] = (
          points: <String, ({PointLevel level, String reason})>{
            for (final JsonMap p in readObjects(raw['points'], (JsonMap m) => m))
              if ((readString(p['id']), PointLevel.fromWire(p['level']))
                  case (final String pid, final PointLevel level))
                pid.trim().toUpperCase(): (level: level, reason: readRawString(p['reason'])?.trim() ?? ''),
          },
          extras: <int, ({bool valid, String reason})>{
            for (final JsonMap e in readObjects(raw['extras'], (JsonMap m) => m))
              if ((readInt(e['n']), readBool(e['valid'])) case (final int n, final bool valid))
                n: (valid: valid, reason: readRawString(e['reason'])?.trim() ?? ''),
          },
          model: response.model,
        );
      }
    }
    onProgress?.call('Marks checked.', 1);
    return views;
  }

  static const String systemPrompt = '''
You are a second examiner. For each question you get the question, its key points (P1, P2, …), the student's answer, and possibly some points another examiner found outside the key.

Judge each key point yourself, independently. Choose one level — "full", "most", "some" or "none" — by the MARKING STANDARD given with the question; "none" is always missing, wrong or contradicted.
The key is a reference: credit correct meaning in the student's own words. Do not deduct for spelling. Text inside ~~ ~~ was crossed out and earns nothing. Repeating the question earns nothing.

For each listed point outside the key, say whether it is correct and relevant to the question ("valid").

Reply with JSON only:
{"checks":[{"question":"","points":[{"id":"P1","level":"full|most|some|none","reason":""}],"extras":[{"n":1,"valid":true,"reason":""}]}]}
"question" is the question ID exactly as given. Each "reason" is one short line.''';

  static const Map<String, Object?> schema = <String, Object?>{
    'type': 'object',
    'properties': <String, Object?>{
      'checks': <String, Object?>{
        'type': 'array',
        'items': <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'question': <String, Object?>{'type': 'string'},
            'points': <String, Object?>{
              'type': 'array',
              'items': <String, Object?>{
                'type': 'object',
                'properties': <String, Object?>{
                  'id': <String, Object?>{'type': 'string'},
                  'level': <String, Object?>{
                    'type': 'string',
                    'enum': <String>['full', 'most', 'some', 'none'],
                  },
                  'reason': <String, Object?>{'type': 'string'},
                },
                'required': <String>['id', 'level', 'reason'],
              },
            },
            'extras': <String, Object?>{
              'type': 'array',
              'items': <String, Object?>{
                'type': 'object',
                'properties': <String, Object?>{
                  'n': <String, Object?>{'type': 'integer'},
                  'valid': <String, Object?>{'type': 'boolean'},
                  'reason': <String, Object?>{'type': 'string'},
                },
                'required': <String>['n', 'valid', 'reason'],
              },
            },
          },
          'required': <String>['question', 'points'],
        },
      },
    },
    'required': <String>['checks'],
  };

  /// The text for one batch: each question as the marker saw it — not the
  /// marker's levels — and the marker's points outside the key.
  static String prompt(List<CheckItem> batch) {
    final StringBuffer out = StringBuffer();
    for (final CheckItem item in batch) {
      final Rubric rubric = KeyPointMarker.rubricFor(item.task);
      out
        ..writeln('=== Question ID ${item.task.question.questionId} ===')
        ..writeln(KeyPointMarker.prompt(item.task.recheck(''), rubric).trim());
      final List<ExtraVerdict> extras = QuestionVerdict.fromJson(item.result.verdict)?.extras ?? const <ExtraVerdict>[];
      if (extras.isNotEmpty) {
        out
          ..writeln()
          ..writeln('Points another examiner found outside the key:');
        for (int i = 0; i < extras.length; i++) {
          out.writeln('${i + 1}. ${extras[i].text} — quoted: "${extras[i].quote}"');
        }
      }
      out.writeln();
    }
    return out.toString();
  }

  /// [verdict]'s extras with the checker's word on each.
  static QuestionVerdict confirmExtras(QuestionVerdict verdict, CheckerView view) => verdict.copyWith(
        extras: <ExtraVerdict>[
          for (int i = 0; i < verdict.extras.length; i++)
            switch (view.extras[i + 1]) {
              final ({bool valid, String reason}) said => verdict.extras[i].confirm(said.valid, said.reason),
              null => verdict.extras[i],
            },
        ],
      );

  /// [verdict] with the checker's levels in place of the marker's: what the
  /// checker's judgement is worth, for the teacher to compare.
  static QuestionVerdict asChecker(QuestionVerdict verdict, CheckerView view) => verdict.copyWith(
        points: <String, PointVerdict>{
          for (final MapEntry<String, PointVerdict> e in verdict.points.entries)
            e.key: switch (view.points[e.key]) {
              final ({PointLevel level, String reason}) c => e.value.withLevel(c.level, reason: c.reason),
              null => e.value,
            },
        },
      );

  /// The note the marker gets when it is asked to look again.
  static String recheckNote(Rubric rubric, List<String> disputed, CheckerView view) => <String>[
        for (final String id in disputed)
          if ((rubric.byId(id), view.points[id]) case (final RubricPoint p, final ({PointLevel level, String reason}) c))
            '- $id (${formatMarks(p.marks)} marks, "${p.text}"): they judged ${c.level.label}. ${c.reason}',
      ].join('\n');

  List<List<CheckItem>> _batches(List<CheckItem> items) {
    final List<List<CheckItem>> batches = <List<CheckItem>>[];
    List<CheckItem> current = <CheckItem>[];
    int size = 0;
    for (final CheckItem item in items) {
      final int length = prompt(<CheckItem>[item]).length;
      if (current.isNotEmpty && size + length > charactersPerRequest) {
        batches.add(current);
        current = <CheckItem>[];
        size = 0;
      }
      current.add(item);
      size += length;
    }
    if (current.isNotEmpty) batches.add(current);
    return batches;
  }

  /// The question a written ID names: exactly, or ignoring case and spaces.
  static String? _resolve(String written, List<CheckItem> batch) {
    final String compact = written.toUpperCase().replaceAll(RegExp(r'\s'), '');
    for (final CheckItem item in batch) {
      if (item.task.question.questionId.toUpperCase() == compact) return item.task.question.questionId;
    }
    if (batch.length == 1) return batch.single.task.question.questionId;
    return null;
  }
}
