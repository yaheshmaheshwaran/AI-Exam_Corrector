import 'package:exam_corrector/domain/question_label.dart';
import 'package:exam_corrector/domain/question_paper.dart';

/// Reads a question paper printed as a table — `Q.No | Question | RBT |
/// (Marks) | CO` — the layout many colleges use (the IoT paper in
/// `user_inputs/qus/`, a KPR CIAT paper):
///
/// ```
/// Section-A (10X1=10 Marks)
/// Q. No Question RBT CO
/// 1 An embedded system is primarily designed to perform _______
/// a) General-purpose computing b) A dedicated application        ← MCQ options, not parts
/// R CO1                                                           ← end of the row
/// Section-C (2X12=24 Marks & 1X6=6 Marks)
/// 21
/// a)                                                              ← a part: right under its number
/// Smart home automation systems …
/// U 12 CO1                                                        ← the Marks column
/// (Or)
/// 21
/// b)
/// …
/// ```
///
/// Returns null when the text is not laid out like this, so the general
/// parser takes over. Every row ends with its RBT/CO cells; that ending is
/// what tells a question's wording from the next question, and it is
/// required of most rows before the layout is accepted.
class TablePaperParser {
  const TablePaperParser();

  static const String version = 'table-paper:v1';

  static final RegExp _section = RegExp(
    r'^\s*(?:Section|SECTION|Part|PART)\s*[-–:]?\s*([A-Z]|[IVX]+)\b\s*(?:\((.*)\))?',
  );
  static final RegExp _formula = RegExp(r'(\d+)\s*[xX×]\s*(\d+(?:\.\d+)?)\s*=\s*(\d+(?:\.\d+)?)');
  static final RegExp _maximum = RegExp(r'Max(?:imum)?\.?\s*Marks\s*[:\-]?\s*(\d+(?:\.\d+)?)', caseSensitive: false);

  /// The RBT and CO cells that end a row, with the Marks cell between them
  /// on papers that print one: `R CO1`, `U 12 CO1`, `Ap 6 CO3`.
  static final RegExp _rowEnd = RegExp(
    r'(?:^|\s)(R|U|Ap|An|Ev|E|C|Cr|K[1-6]|L[1-6]|BL[1-6])\s+(?:(\d+(?:\.\d+)?)\s+)?(CO\s*\d+)\s*$',
  );
  static final RegExp _numberOnly = RegExp(r'^\s*(\d{1,2})\s*$');
  static final RegExp _numberText = RegExp(r'^\s*(\d{1,2})\s*[.)]?\s+(\S.*)$');
  static final RegExp _part = RegExp(r'^\s*\(?([a-h])\)\s*(.*)$');
  static final RegExp _or = RegExp(r'^\s*\(?\s*(?:or|OR|Or)\s*\)?\s*$');
  static final RegExp _noise = RegExp(
    r'^\s*(?:Q\.?|No\.?|Q\.?\s*No\.?|Question(?:\s+RBT)?(?:\s+Marks)?(?:\s+CO)?|Answer\s+(?:All|any).*|.*Page\s+\d+\s+of\s+\d+)\s*$',
    caseSensitive: false,
  );

  QuestionPaper? parse(String text, {String documentId = ''}) {
    final List<String> lines = text.split(RegExp(r'\r?\n'));
    final double? statedTotal = _maximum.firstMatch(text) == null
        ? null
        : double.tryParse(_maximum.firstMatch(text)!.group(1)!);

    final List<QuestionSection> sections = <QuestionSection>[];
    final Map<String, double?> perQuestion = <String, double?>{};
    final List<_Row> rows = <_Row>[];
    _Row? open;
    String? section;
    int? lastNumber;
    bool orPending = false;
    bool awaitingPart = false;
    int ended = 0;

    void close() {
      if (open != null) rows.add(open!);
      open = null;
    }

    for (final String raw in lines) {
      final String line = raw.trim();
      if (line.isEmpty) continue;

      final RegExpMatch? head = _section.firstMatch(line);
      if (head != null && (head.group(2) != null || line.length < 40)) {
        close();
        section = head.group(1);
        final List<RegExpMatch> groups = _formula.allMatches(head.group(2) ?? '').toList();
        sections.add(QuestionSection(
          sectionId: section!,
          title: line,
          statedMarks: groups.isEmpty
              ? null
              : groups.fold<double>(0, (double sum, RegExpMatch m) => sum + double.parse(m.group(3)!)),
        ));
        // One formula, one value: every question in the section is worth it.
        perQuestion[section] = groups.length == 1 ? double.parse(groups.single.group(2)!) : null;
        continue;
      }
      if (section == null) continue; // the paper's header: college, course, date
      if (_noise.hasMatch(line)) continue;
      if (_or.hasMatch(line)) {
        close();
        orPending = true;
        continue;
      }

      // A question number, alone or with its wording.
      final RegExpMatch? alone = _numberOnly.firstMatch(line);
      final RegExpMatch? withText = alone == null ? _numberText.firstMatch(line) : null;
      final int? number = int.tryParse((alone ?? withText)?.group(1) ?? '');
      if (number != null && _follows(number, lastNumber, orPending, open)) {
        close();
        open = _Row(number: number, section: section, alternative: orPending && number == lastNumber);
        orPending = false;
        lastNumber = number;
        awaitingPart = alone != null;
        if (withText != null) open!.add(withText.group(2)!);
        ended += _end(open!);
        continue;
      }
      if (open == null) continue;

      // A part letter right under its number: `21` then `a)`.
      final RegExpMatch? part = _part.firstMatch(line);
      if (awaitingPart && part != null) {
        open!.part = part.group(1)!.toLowerCase();
        awaitingPart = false;
        if (part.group(2)!.isNotEmpty) open!.add(part.group(2)!);
        ended += _end(open!);
        continue;
      }
      awaitingPart = false;
      if (open!.ended) {
        // Text after a row's last cell and before the next number: a stray
        // line (a footer, a note) rather than more of the question.
        continue;
      }
      open!.add(line);
      ended += _end(open!);
    }
    close();

    if (sections.isEmpty || rows.length < 3 || ended < rows.length * 0.6) return null;
    return _build(rows, sections, perQuestion, statedTotal, documentId);
  }

  /// Whether [number] starts a new row: the next question, or the same
  /// number again as the other option of an (Or).
  static bool _follows(int number, int? last, bool orPending, _Row? open) {
    if (last == null) return number >= 1 && number <= 3;
    if (number == last) return orPending;
    if (number != last + 1) return false;
    // `1 An embedded…` must not be mistaken for a number inside an open
    // question; once its row has ended, the next number is the next row.
    return open == null || open.ended || open.text.isEmpty;
  }

  /// Takes the RBT/CO cells off the row's last line; 1 when the row ended.
  static int _end(_Row row) {
    if (row.lines.isEmpty) return 0;
    final RegExpMatch? end = _rowEnd.firstMatch(row.lines.last);
    if (end == null) return 0;
    final String before = row.lines.last.substring(0, end.start).trim();
    if (before.isEmpty) {
      row.lines.removeLast();
    } else {
      row.lines[row.lines.length - 1] = before;
    }
    row.marks = double.tryParse(end.group(2) ?? '');
    row.ended = true;
    return 1;
  }

  QuestionPaper _build(
    List<_Row> rows,
    List<QuestionSection> sections,
    Map<String, double?> perQuestion,
    double? statedTotal,
    String documentId,
  ) {
    final List<Question> questions = <Question>[];
    final List<QuestionChoice> choices = <QuestionChoice>[];
    final List<String> warnings = <String>[];

    int i = 0;
    while (i < rows.length) {
      final _Row first = rows[i];
      final List<_Row> group = <_Row>[first];
      while (i + group.length < rows.length && rows[i + group.length].number == first.number) {
        group.add(rows[i + group.length]);
      }
      i += group.length;

      Question leaf(_Row row, QuestionLabel label) {
        final double? marks = row.marks ?? perQuestion[row.section];
        if (marks == null) warnings.add('Question ${label.display}: no marks found for it.');
        return Question(
          label: label,
          questionText: row.text,
          sectionId: row.section,
          maximumMarks: marks,
          marksStated: marks != null,
        );
      }

      final QuestionLabel number = QuestionLabel(<String>['${first.number}']);
      final bool parts = group.every((_Row r) => r.part != null);
      if (group.length == 1 && !parts) {
        questions.add(leaf(first, number));
        continue;
      }
      if (!parts) {
        // `5 … (Or) 5 …` without letters: name the options a, b, …
        for (int k = 0; k < group.length; k++) {
          group[k].part = String.fromCharCode(0x61 + k);
        }
      }
      final List<Question> subs = <Question>[for (final _Row r in group) leaf(r, number.child(r.part!))];
      questions.add(Question(label: number, questionText: '', sectionId: first.section, subQuestions: subs));
      if (group.any((_Row r) => r.alternative)) {
        choices.add(QuestionChoice(
          options: <List<String>>[
            for (final Question q in subs) <String>[q.questionId],
          ],
          instruction: subs.map((Question q) => q.displayNumber).join(' or '),
        ));
      }
    }

    final QuestionPaper paper = QuestionPaper(
      documentId: documentId,
      questions: questions,
      sections: sections,
      statedTotal: statedTotal,
      choices: choices,
      warnings: warnings,
    );
    // The paper's own totals are the check: each section, and the whole.
    final List<String> checks = <String>[
      for (final QuestionSection s in sections)
        if (s.statedMarks != null)
          if (paper.worthOf(questions.where((Question q) => q.sectionId == s.sectionId).toList()) case final double sum
              when (sum - s.statedMarks!).abs() > 0.01)
            '${s.title}: the questions add up to $sum, not ${s.statedMarks}.',
      if (statedTotal != null && (paper.totalMarks - statedTotal).abs() > 0.01)
        'The questions add up to ${paper.totalMarks}, but the paper says ${statedTotal.toStringAsFixed(0)} marks.',
    ];
    if (checks.isEmpty) return paper;
    return QuestionPaper(
      documentId: documentId,
      questions: questions,
      sections: sections,
      statedTotal: statedTotal,
      choices: choices,
      warnings: <String>[...warnings, ...checks],
    );
  }
}

class _Row {
  _Row({required this.number, required this.section, this.alternative = false});

  final int number;
  final String? section;

  /// Printed after an (Or): the other option of the same question.
  final bool alternative;
  String? part;
  final List<String> lines = <String>[];
  double? marks;
  bool ended = false;

  void add(String line) => lines.add(line);

  String get text => lines.join('\n').trim();
}
