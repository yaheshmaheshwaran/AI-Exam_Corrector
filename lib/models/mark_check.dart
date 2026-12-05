import 'package:exam_corrector/domain/json_read.dart';

/// What the checker — a second model, from another family — made of a mark.
enum CheckOutcome {
  /// The checker's mark was within the teacher band of the marker's.
  agreed,

  /// They disagreed; the marker looked again and its new mark is within the
  /// band of the checker's.
  remarked,

  /// They still disagree after the marker looked again: the teacher decides.
  disagree;

  static CheckOutcome? fromWire(Object? value) {
    for (final CheckOutcome outcome in values) {
      if (outcome.name == value) return outcome;
    }
    return null;
  }
}

/// The checker's verdict on one question's mark.
class MarkCheck {
  const MarkCheck({
    required this.outcome,
    required this.checkerMarks,
    this.reason = '',
    this.model = '',
    this.markerFirst,
    this.disputed = const <String>[],
    this.checkerLevels = const <String, String>{},
  });

  final CheckOutcome outcome;

  /// The mark the checker thought fair.
  final double checkerMarks;

  /// Why, in a line.
  final String reason;

  /// The checking model.
  final String model;

  /// The marker's mark before it looked again; null when it was not asked
  /// to.
  final double? markerFirst;

  /// The key points the two judged differently: the ones the marker was
  /// asked to look at again.
  final List<String> disputed;

  /// The checker's level for each key point, by point ID.
  final Map<String, String> checkerLevels;

  JsonMap toJson() => <String, Object?>{
        'outcome': outcome.name,
        'checkerMarks': checkerMarks,
        if (reason.isNotEmpty) 'reason': reason,
        if (model.isNotEmpty) 'model': model,
        'markerFirst': ?markerFirst,
        if (disputed.isNotEmpty) 'disputed': disputed,
        if (checkerLevels.isNotEmpty) 'checkerLevels': checkerLevels,
      };

  static MarkCheck? fromJson(JsonMap json) {
    final CheckOutcome? outcome = CheckOutcome.fromWire(json['outcome']);
    final double? marks = readDouble(json['checkerMarks']);
    if (outcome == null || marks == null) return null;
    return MarkCheck(
      outcome: outcome,
      checkerMarks: marks,
      reason: readRawString(json['reason']) ?? '',
      model: readString(json['model']) ?? '',
      markerFirst: readDouble(json['markerFirst']),
      disputed: readStringList(json['disputed']),
      checkerLevels: <String, String>{
        for (final MapEntry<String, Object?> e in (readMap(json['checkerLevels']) ?? const <String, Object?>{}).entries)
          if (e.value is String) e.key: e.value! as String,
      },
    );
  }
}

/// A spelling deduction the app suggests and the teacher confirms.
///
/// The teacher's rule (2026-12-04): at most a sixth of the question's marks,
/// rounded down to a half — a 12-mark question loses at most 2, a 6-mark
/// question 1, a 2-mark question or an MCQ nothing — scaled by how many words
/// are misspelt. Suggested only: the misspelling flags come from the reader
/// and are not yet reliable, so it never counts until the teacher confirms.
class SpellingSuggestion {
  const SpellingSuggestion({required this.words, required this.deduction, required this.maximum});

  /// The words flagged as possibly misspelt, as the student wrote them.
  final List<String> words;

  /// The marks the app suggests taking off.
  final double deduction;

  /// The most this question may lose for spelling.
  final double maximum;

  /// The most a question worth [marks] may lose: a sixth, rounded down to a
  /// half.
  static double maximumFor(double marks) => (marks / 6 * 2).floorToDouble() / 2;

  /// The suggestion for [words] on a question worth [marks]; null when
  /// nothing is flagged or the question is too small to lose marks.
  ///
  /// [half] and [all] are how many misspelt words reach half the most and
  /// the most: 3 and 6 as standard; a strict paper reaches them sooner.
  static SpellingSuggestion? suggest(List<String> words, double marks, {int half = 3, int all = 6}) {
    final double maximum = maximumFor(marks);
    if (words.isEmpty || maximum <= 0) return null;
    final double deduction = words.length >= all
        ? maximum
        : words.length >= half
            ? (maximum / 2 * 2).floorToDouble() / 2
            : 0.5;
    return SpellingSuggestion(
      words: words,
      deduction: deduction.clamp(0.5, maximum).toDouble(),
      maximum: maximum,
    );
  }

  JsonMap toJson() => <String, Object?>{'words': words, 'deduction': deduction, 'maximum': maximum};

  static SpellingSuggestion? fromJson(JsonMap json) {
    final double? deduction = readDouble(json['deduction']);
    final double? maximum = readDouble(json['maximum']);
    if (deduction == null || maximum == null) return null;
    return SpellingSuggestion(words: readStringList(json['words']), deduction: deduction, maximum: maximum);
  }
}
