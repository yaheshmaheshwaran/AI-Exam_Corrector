import 'package:exam_corrector/domain/json_read.dart';
import 'package:exam_corrector/marking/rubric/rubric.dart';
import 'package:exam_corrector/marking/rubric/strictness.dart';

/// The AI's judgement of one key point: a level, and the student's words
/// that show it.
class PointVerdict {
  const PointVerdict({
    required this.id,
    required this.level,
    this.quote = '',
    this.reason = '',
    this.flags = const <PointFlag>{},
  });

  final String id;
  final PointLevel level;
  final String quote;
  final String reason;

  /// What the marker noticed about how the point was made — named only, a
  /// small error, loose wording…: the rules decide what each costs in the
  /// paper's mode.
  final Set<PointFlag> flags;

  PointVerdict withLevel(PointLevel level, {String? reason}) =>
      PointVerdict(id: id, level: level, quote: quote, reason: reason ?? this.reason, flags: flags);

  JsonMap toJson() => <String, Object?>{
        'id': id,
        'level': level.name,
        if (quote.isNotEmpty) 'quote': quote,
        if (reason.isNotEmpty) 'reason': reason,
        if (flags.isNotEmpty) 'flags': <String>[for (final PointFlag f in flags) f.wire],
      };

  static PointVerdict? fromJson(JsonMap json) {
    final String? id = readString(json['id']);
    final PointLevel? level = PointLevel.fromWire(json['level']);
    if (id == null || level == null) return null;
    return PointVerdict(
      id: id.trim().toUpperCase(),
      level: level,
      quote: readRawString(json['quote'])?.trim() ?? '',
      reason: readRawString(json['reason'])?.trim() ?? '',
      flags: <PointFlag>{
        for (final Object? f in readList(json['flags']))
          if (PointFlag.fromWire(f) case final PointFlag flag) flag,
      },
    );
  }
}

/// A correct point the student made that no key point covers — the key is a
/// reference, not a script (the teacher's rule, 2026-12-05).
class ExtraVerdict {
  const ExtraVerdict({required this.text, required this.level, this.quote = '', this.confirmed, this.reason = ''});

  final String text;
  final PointLevel level;
  final String quote;

  /// What the checker said: true correct and relevant, false not, null not
  /// checked.
  final bool? confirmed;
  final String reason;

  ExtraVerdict confirm(bool? valid, String reason) =>
      ExtraVerdict(text: text, level: level, quote: quote, confirmed: valid, reason: reason);

  JsonMap toJson() => <String, Object?>{
        'text': text,
        'level': level.name,
        if (quote.isNotEmpty) 'quote': quote,
        'confirmed': ?confirmed,
        if (reason.isNotEmpty) 'reason': reason,
      };

  static ExtraVerdict? fromJson(JsonMap json) {
    final String? text = readString(json['text']) ?? readString(json['point']);
    final PointLevel level = PointLevel.fromWire(json['level']) ?? PointLevel.full;
    if (text == null || level == PointLevel.none) return null;
    return ExtraVerdict(
      text: text,
      level: level,
      quote: readRawString(json['quote'])?.trim() ?? '',
      confirmed: readBool(json['confirmed']),
      reason: readRawString(json['reason'])?.trim() ?? '',
    );
  }
}

/// Everything the marker judged about one answer. Marks are never in it:
/// the rules work them out.
class QuestionVerdict {
  const QuestionVerdict({
    required this.points,
    this.extras = const <ExtraVerdict>[],
    this.wrong = const <String>[],
    this.understood = '',
    this.feedback = '',
    this.confidence = 0.8,
  });

  /// By point ID.
  final Map<String, PointVerdict> points;
  final List<ExtraVerdict> extras;

  /// Statements in the answer that are wrong, as the student put them.
  final List<String> wrong;
  final String understood;
  final String feedback;
  final double confidence;

  QuestionVerdict copyWith({Map<String, PointVerdict>? points, List<ExtraVerdict>? extras}) => QuestionVerdict(
        points: points ?? this.points,
        extras: extras ?? this.extras,
        wrong: wrong,
        understood: understood,
        feedback: feedback,
        confidence: confidence,
      );

  /// The marker's JSON, read against [rubric]: a point the rubric does not
  /// have is dropped, a point the marker left out is None.
  static QuestionVerdict fromMarker(JsonMap? raw, Rubric rubric) {
    final Map<String, PointVerdict> given = <String, PointVerdict>{
      for (final PointVerdict v in readObjects(raw?['points'], PointVerdict.fromJson))
        if (rubric.byId(v.id) != null) v.id: v,
    };
    return QuestionVerdict(
      points: <String, PointVerdict>{
        for (final RubricPoint p in rubric.points)
          p.id: given[p.id] ??
              PointVerdict(id: p.id, level: PointLevel.none, reason: 'The marker did not judge this point.'),
      },
      extras: readObjects(raw?['extras'], ExtraVerdict.fromJson),
      wrong: <String>[
        for (final Object? w in readList(raw?['wrong']))
          if (w is String && w.trim().isNotEmpty)
            w.trim()
          else if (readMap(w) case final JsonMap m)
            if (readString(m['statement']) case final String s) s,
      ],
      understood: readRawString(raw?['understood'])?.trim() ?? '',
      feedback: readRawString(raw?['feedback'])?.trim() ?? '',
      confidence: readConfidence(raw?['confidence'], orElse: 0.8),
    );
  }

  JsonMap toJson() => <String, Object?>{
        'points': <JsonMap>[for (final PointVerdict v in points.values) v.toJson()],
        'extras': <JsonMap>[for (final ExtraVerdict e in extras) e.toJson()],
        'wrong': wrong,
        'understood': understood,
        'feedback': feedback,
        'confidence': confidence,
      };

  static QuestionVerdict? fromJson(JsonMap? json) {
    if (json == null) return null;
    return QuestionVerdict(
      points: <String, PointVerdict>{
        for (final PointVerdict v in readObjects(json['points'], PointVerdict.fromJson)) v.id: v,
      },
      extras: readObjects(json['extras'], ExtraVerdict.fromJson),
      wrong: readStringList(json['wrong']),
      understood: readRawString(json['understood']) ?? '',
      feedback: readRawString(json['feedback']) ?? '',
      confidence: readConfidence(json['confidence'], orElse: 0.8),
    );
  }
}
