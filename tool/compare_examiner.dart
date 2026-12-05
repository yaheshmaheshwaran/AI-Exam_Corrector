// Compares Marklume's marks with an examiner's, question by question.
//
//   dart run tool/compare_examiner.dart [--examiner <csv>] <marks.json> [<marks.json> …]
//
//   <marks.json>      written by `tool/mark_check.dart` (OUT=…); give two runs to
//                     see whether marking repeats itself exactly
//   --examiner <csv>  the examiner's marks, one line per question: `question,marks`
//                     (`11,1.5` · `21b,11` · `Q22(a),9`); default
//                     ~/Documents/marklume-private/scriptA-examiner-marks.csv
//
// The examiner's marks are a hidden reference: this reads them only after
// marking has finished, and nothing here is ever sent to a model or read by
// the app.
//
// A question agrees when Marklume is within the band teachers themselves
// differ by: 1 mark on a question worth up to 2, otherwise 15% of it (at
// least 1).
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

void main(List<String> args) {
  String examinerPath = '${Platform.environment['HOME']}/Documents/marklume-private/scriptA-examiner-marks.csv';
  final List<String> runs = <String>[];
  for (int i = 0; i < args.length; i++) {
    if (args[i] == '--examiner' && i + 1 < args.length) {
      examinerPath = args[++i];
    } else {
      runs.add(args[i]);
    }
  }
  if (runs.isEmpty) {
    stderr.writeln('Give at least one marks.json from tool/mark_check.dart.');
    exitCode = 2;
    return;
  }
  final File examinerFile = File(examinerPath);
  if (!examinerFile.existsSync()) {
    stderr.writeln('No examiner marks at $examinerPath.');
    exitCode = 2;
    return;
  }
  final Map<String, double> examiner = <String, double>{
    for (final String line in examinerFile.readAsLinesSync())
      if (line.split(',') case [final String q, final String m, ...] when double.tryParse(m.trim()) != null)
        _label(q): double.parse(m.trim()),
  };

  final List<Map<String, ({double marks, double maximum, bool counted})>> marked = <Map<String, ({double marks, double maximum, bool counted})>>[
    for (final String run in runs) _read(run),
  ];

  for (int r = 0; r < runs.length; r++) {
    final Map<String, ({double marks, double maximum, bool counted})> marks = marked[r];
    stdout.writeln('\n== ${runs[r]}');
    stdout.writeln('${'Q'.padRight(6)}${'max'.padLeft(5)}${'ours'.padLeft(7)}${'exam'.padLeft(7)}${'diff'.padLeft(7)}');
    final List<double> errors = <double>[];
    int within = 0;
    int exact = 0;
    double ours = 0;
    double theirs = 0;
    final Map<String, List<double>> sections = <String, List<double>>{};
    for (final MapEntry<String, ({double marks, double maximum, bool counted})> e in marks.entries) {
      if (!e.value.counted) continue;
      final double? ex = examiner[e.key];
      if (ex == null) continue;
      final double diff = e.value.marks - ex;
      final bool agrees = diff.abs() <= _band(e.value.maximum) + 1e-9;
      errors.add(diff.abs());
      if (agrees) within++;
      if (diff.abs() < 1e-9) exact++;
      ours += e.value.marks;
      theirs += ex;
      final String section = _section(e.key, e.value.maximum);
      final List<double> s = sections.putIfAbsent(section, () => <double>[0, 0]);
      s[0] += e.value.marks;
      s[1] += ex;
      stdout.writeln('${e.key.padRight(6)}${_f(e.value.maximum).padLeft(5)}${_f(e.value.marks).padLeft(7)}'
          '${_f(ex).padLeft(7)}${(diff >= 0 ? '+${_f(diff)}' : _f(diff)).padLeft(7)}${agrees ? '' : '   ✗'}');
    }
    if (errors.isEmpty) {
      stdout.writeln('No question matched the examiner file.');
      continue;
    }
    final double mae = errors.reduce((double a, double b) => a + b) / errors.length;
    stdout.writeln('');
    for (final MapEntry<String, List<double>> s in sections.entries) {
      stdout.writeln('${s.key.padRight(28)} ours ${_f(s.value[0])}  examiner ${_f(s.value[1])}');
    }
    stdout.writeln('Total                        ours ${_f(ours)}  examiner ${_f(theirs)}  (${ours >= theirs ? '+' : ''}${_f(ours - theirs)})');
    stdout.writeln('Within the teacher band: $within of ${errors.length} '
        '(${(within / errors.length * 100).round()}%) · exact $exact · mean error ${mae.toStringAsFixed(2)}');
  }

  if (marked.length > 1) {
    final Set<String> differ = <String>{
      for (final String q in marked.first.keys)
        for (final Map<String, ({double marks, double maximum, bool counted})> other in marked.skip(1))
          if ((other[q]?.marks ?? -1) != marked.first[q]!.marks) q,
    };
    stdout.writeln('\nBetween runs: ${differ.isEmpty ? 'every mark the same' : 'different on ${differ.join(', ')}'}');
  }
}

Map<String, ({double marks, double maximum, bool counted})> _read(String path) {
  final Map<String, Object?> json = jsonDecode(File(path).readAsStringSync()) as Map<String, Object?>;
  return <String, ({double marks, double maximum, bool counted})>{
    for (final Object? q in json['questions']! as List<Object?>)
      if (q case final Map<String, Object?> m)
        _label('${m['question']}'): (
          marks: (m['marks']! as num).toDouble(),
          maximum: (m['maximum']! as num).toDouble(),
          counted: m['counted'] != false,
        ),
  };
}

/// `Q21(b)`, `21 b`, `21b` → `21b`.
String _label(String text) => text.toLowerCase().replaceAll(RegExp(r'^q(?:uestion)?\.?\s*'), '').replaceAll(RegExp(r'[^0-9a-z]'), '');

String _section(String label, double maximum) => maximum <= 1
    ? 'Section A (MCQ)'
    : maximum <= 2
        ? 'Section B (2 marks)'
        : 'Section C (long)';

double _band(double maximum) => maximum <= 2 ? 1 : math.max(1, 0.15 * maximum);

String _f(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(v * 2 == (v * 2).roundToDouble() ? 1 : 2);
