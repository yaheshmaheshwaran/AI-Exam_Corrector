import 'package:exam_corrector/marking/rubric/rubric.dart';

/// Something the marker noticed about how a point was made, whatever the
/// mode: the rules decide what each costs in each mode.
enum PointFlag {
  /// The key term is written, but not explained.
  namedOnly('named_only', 'only named, not explained'),

  /// A small factual slip in an otherwise correct point.
  minorError('minor_error', 'a small error'),

  /// The right idea, in everyday words instead of the technical term.
  looseTerms('loose_terms', 'loose wording'),

  /// Something elsewhere in the answer says the opposite.
  contradicted('contradicted', 'contradicted elsewhere in the answer'),

  /// The words were hard to read; the reading may not be what was written.
  unclearReading('unclear_reading', 'unclear handwriting');

  const PointFlag(this.wire, this.words);

  final String wire;

  /// What it means, in the teacher's words.
  final String words;

  static PointFlag? fromWire(Object? value) {
    for (final PointFlag flag in values) {
      if (flag.wire == '$value'.trim().toLowerCase() || flag.name == '$value') return flag;
    }
    return null;
  }
}

/// How strictly a paper is marked — the teacher's choice, per paper.
///
/// Strictness is two things a teacher does, and the app does both:
/// - **what they accept as shown** — the AI judges each point against this
///   mode's written standard ([standard]);
/// - **what partial work is worth** — the rules value each level, cap it
///   where the answer only names a term or has a slip, and round.
///
/// The level values are not invented: Medium is the standard scheme (a point
/// partly made earns half, made with a small gap three quarters). Easy gives
/// the benefit of the doubt of half a band — each partial level is worth the
/// midpoint between it and the level above; Hard withholds half a band — the
/// midpoint between it and the level below. A complete point always earns
/// everything, and a missing one nothing, in every mode.
enum MarkingStrictness {
  easy(
    'Easy',
    'Lenient: credits the right idea in the student\'s own words, gives the benefit of the doubt, rounds up.',
  ),
  medium(
    'Medium',
    'Standard: marks to the key as a typical examiner does, rounds to the nearest half mark.',
  ),
  hard(
    'Hard',
    'Strict: needs precise terms and every part of each point, no benefit of the doubt, rounds down.',
  );

  const MarkingStrictness(this.label, this.description);

  final String label;
  final String description;

  static MarkingStrictness fromWire(Object? value) {
    for (final MarkingStrictness mode in values) {
      if (mode.name == '$value'.trim().toLowerCase()) return mode;
    }
    return MarkingStrictness.medium;
  }

  /// The share of a point's marks [level] earns in this mode.
  double value(PointLevel level) => switch ((this, level)) {
        (_, PointLevel.full) => 1,
        (_, PointLevel.none) => 0,
        (MarkingStrictness.easy, PointLevel.most) => 0.875,
        (MarkingStrictness.easy, PointLevel.some) => 0.625,
        (MarkingStrictness.medium, PointLevel.most) => 0.75,
        (MarkingStrictness.medium, PointLevel.some) => 0.5,
        (MarkingStrictness.hard, PointLevel.most) => 0.625,
        (MarkingStrictness.hard, PointLevel.some) => 0.25,
      };

  /// The most a point flagged with [flags] may be judged in this mode, and
  /// why; null when nothing caps it.
  ({PointLevel level, String why})? cap(Set<PointFlag> flags) {
    if (this == MarkingStrictness.easy) return null;
    if (this == MarkingStrictness.hard && flags.contains(PointFlag.contradicted)) {
      return (level: PointLevel.none, why: PointFlag.contradicted.words);
    }
    if (flags.contains(PointFlag.namedOnly)) return (level: PointLevel.some, why: PointFlag.namedOnly.words);
    if (flags.contains(PointFlag.minorError)) return (level: PointLevel.most, why: PointFlag.minorError.words);
    if (this == MarkingStrictness.hard && flags.contains(PointFlag.looseTerms)) {
      return (level: PointLevel.most, why: PointFlag.looseTerms.words);
    }
    return null;
  }

  /// [marks] rounded to a half mark: up in Easy, to the nearest in Medium,
  /// down in Hard — as lenient and strict teachers settle a fraction.
  double round(double marks) {
    final double halves = marks * 2;
    // A hair's breadth either side of a half is that half: 2.9999… is 3.
    final double settled = (halves - halves.roundToDouble()).abs() < 1e-6 ? halves.roundToDouble() : halves;
    return switch (this) {
          MarkingStrictness.easy => settled.ceilToDouble(),
          MarkingStrictness.medium => settled.roundToDouble(),
          MarkingStrictness.hard => settled.floorToDouble(),
        } /
        2;
  }

  /// How rounding is described: "rounded up", "rounded", "rounded down".
  String get roundingWords => switch (this) {
        MarkingStrictness.easy => 'rounded up to a half mark',
        MarkingStrictness.medium => 'rounded to the nearest half mark',
        MarkingStrictness.hard => 'rounded down to a half mark',
      };

  /// Whether a correct point outside the key, made at [level], earns
  /// anything: in Hard only one made in full.
  bool creditsExtra(PointLevel level) =>
      level != PointLevel.none && (this != MarkingStrictness.hard || level == PointLevel.full);

  /// How many misspelt words reach a quarter and half of the most a
  /// question may lose for spelling, and the most; null when this mode
  /// suggests no deduction at all.
  ({int some, int half, int all})? get spellingSteps => switch (this) {
        MarkingStrictness.easy => null,
        MarkingStrictness.medium => (some: 1, half: 3, all: 6),
        MarkingStrictness.hard => (some: 1, half: 2, all: 4),
      };

  /// What the AI is told this mode accepts — the same words for the marker
  /// and the checker, so both judge to one standard.
  String get standard => switch (this) {
        MarkingStrictness.easy => '''
MARKING STANDARD: EASY (lenient, candidate-centred).
- "full": the right idea is there in the student's own words, even if informal or not fully worded.
- "most": the idea is mostly there; a missing detail or a small slip.
- "some": a relevant start: the point is named, or partly right.
- Everyday wording is accepted in place of the technical term.
- Where handwriting is unclear but the intended word is evident from the context, give the benefit of the doubt.''',
        MarkingStrictness.medium => '''
MARKING STANDARD: MEDIUM (the standard scheme).
- "full": the point is correct and complete.
- "most": correct, with a small gap or imprecision.
- "some": partly right, or only named without the explanation the point needs.
- A reasonable paraphrase of the technical term is accepted.
- Judge the words as they are read.''',
        MarkingStrictness.hard => '''
MARKING STANDARD: HARD (strict, rubric-focused).
- "full": every element of the point, in precise technical terms; a diagram must be labelled.
- "most": correct but with any gap, imprecision or loose wording.
- "some": only part of the point, or named without explanation.
- The technical term is required for "full".
- No benefit of the doubt: judge the words exactly as read.''',
      };
}
