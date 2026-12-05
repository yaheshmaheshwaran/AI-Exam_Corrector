import 'package:exam_corrector/core/utils/marks_format.dart';
import 'package:exam_corrector/marking/stage_store.dart';

/// How well an answer makes one key point. The AI only ever picks one of
/// these; what each is worth is fixed here, so the same judgement always
/// earns the same marks (the teacher's choice, 2026-12-05).
enum PointLevel {
  full(1, 'Full', 'the point is made correctly and completely'),
  most(0.75, 'Most', 'correct, with a small gap'),
  some(0.5, 'Some', 'partly right, or only named without explanation'),
  none(0, 'None', 'missing or wrong');

  const PointLevel(this.fraction, this.label, this.meaning);

  /// The share of the point's marks it earns.
  final double fraction;
  final String label;
  final String meaning;

  /// Levels as the AI writes them; the three-level words of the first
  /// marker are read too.
  static PointLevel? fromWire(Object? value) => switch ('$value'.trim().toLowerCase()) {
        'full' || 'found' => PointLevel.full,
        'most' => PointLevel.most,
        'some' || 'partly' || 'partial' => PointLevel.some,
        'none' || 'missing' => PointLevel.none,
        _ => null,
      };

  /// How many steps apart two levels are.
  int stepsFrom(PointLevel other) => (index - other.index).abs();
}

/// One key point: what earns it, and what it is worth.
class RubricPoint {
  const RubricPoint({required this.id, required this.text, required this.marks, this.fullCredit = ''});

  /// `P1`, `P2`… in key order.
  final String id;
  final String text;
  final double marks;

  /// What the key says full credit for the point looks like.
  final String fullCredit;
}

/// A question's key as rules read it: points with marks that add up to the
/// question's maximum, and the notes beside them.
///
/// Built from the key's text — the AI's key and the teacher's corrections
/// are written in the same shape, a line per point ending in its marks:
/// `- Names the mitochondrion [2] — full credit: …`. A key with no such
/// lines (a teacher's model answer in prose) is one point worth the whole
/// question.
class Rubric {
  const Rubric({required this.points, required this.maximum, this.notes = '', this.scaled = false});

  final List<RubricPoint> points;
  final double maximum;

  /// The lines that are not points: what a full answer has, notes.
  final String notes;

  /// The points' marks did not add up to the maximum and were scaled so they
  /// do.
  final bool scaled;

  static final RegExp _line =
      RegExp(r'^\s*(?:[-*•]|\d+[.)])?\s*(.+?)\s*\[\s*(\d+(?:\.\d+)?)\s*(?:marks?)?\s*\]\s*(?:[—–-]\s*full credit:\s*(.*))?$',
          caseSensitive: false);

  static Rubric parse(String keyText, double maximum) {
    final List<RubricPoint> points = <RubricPoint>[];
    final List<String> notes = <String>[];
    for (final String line in keyText.split('\n')) {
      if (line.trim().isEmpty) continue;
      final RegExpMatch? m = _line.firstMatch(line);
      final double? marks = m == null ? null : double.tryParse(m.group(2)!);
      if (m == null || marks == null || marks <= 0) {
        notes.add(line.trim());
        continue;
      }
      points.add(RubricPoint(
        id: 'P${points.length + 1}',
        text: m.group(1)!.trim(),
        marks: marks,
        fullCredit: m.group(3)?.trim() ?? '',
      ));
    }
    if (points.isEmpty) {
      return Rubric(
        points: <RubricPoint>[
          RubricPoint(id: 'P1', text: keyText.trim().isEmpty ? 'A correct answer to the question' : keyText.trim(), marks: maximum),
        ],
        maximum: maximum,
      );
    }
    final double sum = points.fold<double>(0, (double s, RubricPoint p) => s + p.marks);
    final bool off = maximum > 0 && (sum - maximum).abs() > 1e-6;
    return Rubric(
      points: off
          ? <RubricPoint>[
              for (final RubricPoint p in points)
                RubricPoint(id: p.id, text: p.text, marks: p.marks * maximum / sum, fullCredit: p.fullCredit),
            ]
          : points,
      maximum: maximum,
      notes: notes.join('\n'),
      scaled: off,
    );
  }

  RubricPoint? byId(String id) {
    final String wanted = id.trim().toUpperCase();
    for (final RubricPoint p in points) {
      if (p.id == wanted) return p;
    }
    return null;
  }

  /// Changes whenever a point, its marks or the notes change: what the
  /// verdicts kept for identical answers are tied to.
  String get version => StageStore.fingerprint(<Object?>[
        for (final RubricPoint p in points) <Object?>[p.text, p.marks, p.fullCredit],
        notes,
        maximum,
      ]);

  /// The points as the marker and the checker read them.
  String get promptText => <String>[
        for (final RubricPoint p in points)
          '${p.id} (${formatMarks(p.marks)} mark${p.marks == 1 ? '' : 's'}): ${p.text}'
              '${p.fullCredit.isEmpty ? '' : ' — full credit: ${p.fullCredit}'}',
        if (notes.isNotEmpty) notes,
      ].join('\n');
}
