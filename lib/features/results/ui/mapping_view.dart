import 'package:flutter/material.dart';

import 'package:exam_corrector/core/utils/marks_format.dart';
import 'package:exam_corrector/domain/exam_assessment.dart';
import 'package:exam_corrector/domain/evidence.dart';
import 'package:exam_corrector/domain/exam_document.dart';
import 'package:exam_corrector/domain/geometry.dart';
import 'package:exam_corrector/domain/paper_snaps.dart';
import 'package:exam_corrector/features/results/ui/page_snap.dart';
import 'package:exam_corrector/domain/page_region.dart';
import 'package:exam_corrector/domain/question_paper.dart';
import 'package:exam_corrector/domain/student_answer.dart';
import 'package:exam_corrector/shared/ui/ui.dart';

/// A scanned script, mapped: every question of the paper with the answer
/// found for it, where it is, and how the mapping was decided.
///
/// The first end-to-end screen of the scanner. No marks: it shows whether
/// the reading and the mapping are right, so they can be fixed before
/// marking is built on them.
class MappingView extends StatelessWidget {
  const MappingView({super.key, required this.assessment, this.onOpenPages, this.summary});

  final ExamAssessment assessment;

  /// Opens the page viewer with every region outlined.
  final VoidCallback? onOpenPages;

  /// One line saying what was mapped.
  final String? summary;

  /// Below this a mapping is shown for the teacher to check.
  static const double unsureBelow = 0.8;

  @override
  Widget build(BuildContext context) {
    final QuestionPaper paper = assessment.questionPaper;
    final List<Question> questions = paper.markable;
    final Map<String?, List<Question>> bySection = <String?, List<Question>>{};
    for (final Question q in questions) {
      bySection.putIfAbsent(q.sectionId, () => <Question>[]).add(q);
    }
    final List<String> loose = <String>[
      ...assessment.alignment.unassignedRegionIds,
    ];
    final List<Question> unanswered = <Question>[
      for (final Question q in questions)
        if (assessment.answers[q.questionId]?.isEmpty ?? true) q,
    ];

    final List<Widget> rows = <Widget>[
      InfoBanner(
        icon: Icons.account_tree_outlined,
        tone: ToneKind.primary,
        title: summary ?? 'Scanned and mapped',
        body: 'Each question with the answer found for it. Marking is not part of this version: check that '
            'the right writing sits under each question. Words underlined in amber may be misspelt '
            '(the spelling check read them differently).',
        action: onOpenPages == null
            ? null
            : OutlinedButton.icon(
                onPressed: onOpenPages,
                icon: const Icon(Icons.find_in_page_outlined, size: 16),
                label: const Text('Open pages'),
              ),
      ),
      if (assessment.warnings.isNotEmpty) _Warnings(warnings: assessment.warnings),
    ];

    for (final QuestionSection section in paper.sections) {
      final List<Question>? inSection = bySection.remove(section.sectionId);
      if (inSection == null || inSection.isEmpty) continue;
      rows.add(_SectionHeader(section: section, count: inSection.length));
      for (final Question q in inSection) {
        rows.add(_QuestionCard(question: q, assessment: assessment));
      }
    }
    for (final List<Question> rest in bySection.values) {
      if (paper.sections.isNotEmpty) {
        rows.add(const _SectionHeader(title: 'Not in a section'));
      }
      for (final Question q in rest) {
        rows.add(_QuestionCard(question: q, assessment: assessment));
      }
    }

    if (loose.isNotEmpty) {
      rows.add(const _SectionHeader(title: 'Writing not placed under any question'));
      for (final String id in loose) {
        rows.add(_LooseWriting(regionId: id, assessment: assessment));
      }
    }
    // Ink only the spelling check read: examiner's ticks and marks, the
    // facing page's edge, or writing the main reader missed.
    final List<PageRegion> checkOnly = <PageRegion>[
      for (final ExamPage p in assessment.answerSheet.pages)
        for (final PageRegion r in p.regions)
          if (r.origin == RegionOrigin.checkOnly && (r.detectedText ?? '').trim().isNotEmpty) r,
    ];
    if (checkOnly.isNotEmpty) {
      rows.add(const _SectionHeader(title: 'Ink the reader left out — check on the page'));
      rows.add(Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
        child: Text(
          'Only the spelling check saw these. Most are examiner\'s ticks or marks, or the edge of the facing '
          'page; if one is the student\'s writing, it is missing from the answer above.',
          style: context.text.caption,
        ),
      ));
      rows.add(Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
        child: Wrap(
          spacing: 6,
          runSpacing: 6,
          children: <Widget>[
            for (final PageRegion r in checkOnly)
              _Chip(text: 'p${r.pageNumber}: ${r.detectedText!.trim()}', tone: ToneKind.neutral),
          ],
        ),
      ));
    }
    if (unanswered.isNotEmpty) {
      rows.add(const _SectionHeader(title: 'Not answered'));
      rows.add(Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 16),
        child: Wrap(
          spacing: 6,
          runSpacing: 6,
          children: <Widget>[
            for (final Question q in unanswered)
              _Chip(text: q.displayNumber, tone: ToneKind.neutral),
          ],
        ),
      ));
    }

    return ListView(
      key: const Key('mapping-view'),
      padding: const EdgeInsets.fromLTRB(16, 72, 16, 24),
      children: rows,
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({this.section, this.title, this.count});

  final QuestionSection? section;
  final String? title;
  final int? count;

  @override
  Widget build(BuildContext context) {
    final String heading = title ?? section!.title;
    final String? marks = section?.statedMarks == null ? null : '${formatMarks(section!.statedMarks!)} marks';
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 14, 4, 8),
      child: Row(
        children: <Widget>[
          Text(heading, style: Theme.of(context).textTheme.titleSmall),
          if (marks != null) ...<Widget>[
            const SizedBox(width: 8),
            Text(marks, style: context.text.caption),
          ],
          if (count != null) ...<Widget>[
            const SizedBox(width: 8),
            Text('$count question${count == 1 ? '' : 's'}', style: context.text.caption),
          ],
        ],
      ),
    );
  }
}

class _QuestionCard extends StatefulWidget {
  const _QuestionCard({required this.question, required this.assessment});

  final Question question;
  final ExamAssessment assessment;

  @override
  State<_QuestionCard> createState() => _QuestionCardState();
}

class _QuestionCardState extends State<_QuestionCard> {
  /// The snaps are shown only when the teacher opens them, card by card.
  bool _snapsOpen = false;

  Question get question => widget.question;
  ExamAssessment get assessment => widget.assessment;

  @override
  Widget build(BuildContext context) {
    final AppColors c = context.colors;
    final StudentAnswer? answer = assessment.answers[question.questionId];
    final QuestionAlignment? alignment = assessment.alignment.alignments[question.questionId];
    final bool answered = answer != null && !answer.isEmpty;
    final bool unsure = alignment != null && alignment.confidence < MappingView.unsureBelow;
    final QuestionChoice? choice = assessment.questionPaper.choiceWithOption(question.questionId);
    final TextTheme text = Theme.of(context).textTheme;

    return Container(
      key: Key('mapping-q-${question.questionId}'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: unsure ? Color.lerp(c.surface, c.warningFill, 0.6) : c.surface,
        border: Border.all(color: unsure ? c.warningBorder : c.border),
        borderRadius: BorderRadius.circular(AppTheme.controlRadius),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              _Chip(text: question.displayNumber, tone: answered ? ToneKind.primary : ToneKind.neutral, strong: true),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  question.questionText.isEmpty ? '(no question text)' : question.questionText,
                  style: text.bodyMedium,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (question.maximumMarks != null) ...<Widget>[
                const SizedBox(width: 8),
                Text('${formatMarks(question.maximumMarks!)} mark${question.maximumMarks == 1 ? '' : 's'}',
                    style: context.text.caption),
              ],
            ],
          ),
          if (choice != null) ...<Widget>[
            const SizedBox(height: 4),
            Text('Choice: ${_choiceText(choice)}', style: context.text.caption),
          ],
          if (question.hasMarkScheme) ...<Widget>[
            const SizedBox(height: 4),
            Text('Scheme: ${question.markScheme}',
                style: context.text.caption, maxLines: 3, overflow: TextOverflow.ellipsis),
          ],
          const SizedBox(height: 8),
          if (!answered)
            Text('Not answered', style: context.text.caption.copyWith(fontStyle: FontStyle.italic)),
          ..._snaps(context, answered ? answer : null),
          if (answered) ...<Widget>[
            Wrap(
              spacing: 6,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                _Chip(text: _pages(answer.pages), tone: ToneKind.neutral),
                if (alignment != null)
                  for (final AlignmentMethod m in alignment.methods.toSet())
                    _Chip(text: _method(m), tone: m == AlignmentMethod.teacher ? ToneKind.success : ToneKind.neutral),
                if (alignment != null)
                  _Chip(
                    text: unsure
                        ? 'unsure — ${(alignment.confidence * 100).round()}%'
                        : '${(alignment.confidence * 100).round()}% sure',
                    tone: unsure ? ToneKind.warning : ToneKind.success,
                  ),
                if (answer.diagrams.isNotEmpty)
                  _Chip(text: '${answer.diagrams.length} diagram${answer.diagrams.length == 1 ? '' : 's'}',
                      tone: ToneKind.neutral),
              ],
            ),
            if (alignment != null && alignment.notes.isNotEmpty) ...<Widget>[
              const SizedBox(height: 4),
              for (final String note in alignment.notes) Text(note, style: context.text.caption),
            ],
            const SizedBox(height: 8),
            _AnswerText(items: answer.textEvidence),
          ],
        ],
      ),
    );
  }

  /// The toggle that shows or hides this question's snaps, and the snaps:
  /// the question as printed, then the answer as written on each page.
  List<Widget> _snaps(BuildContext context, StudentAnswer? answer) {
    final Widget? questionSnap = _questionSnap();
    final List<Widget> answerSnaps = answer == null ? const <Widget>[] : _answerSnaps(answer);
    if (questionSnap == null && answerSnaps.isEmpty) return const <Widget>[];
    final String what = <String>[
      if (questionSnap != null) 'question',
      if (answerSnaps.isNotEmpty) '${answerSnaps.length} answer page${answerSnaps.length == 1 ? '' : 's'}',
    ].join(' + ');
    return <Widget>[
      const SizedBox(height: 4),
      TextButton.icon(
        key: Key('snaps-toggle-${question.questionId}'),
        style: TextButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          minimumSize: const Size(0, 30),
          visualDensity: VisualDensity.compact,
        ),
        onPressed: () => setState(() => _snapsOpen = !_snapsOpen),
        icon: Icon(_snapsOpen ? Icons.expand_less : Icons.expand_more, size: 18),
        label: Text('${_snapsOpen ? 'Hide' : 'Show'} snaps ($what)'),
      ),
      if (_snapsOpen) ...<Widget>[
        if (questionSnap != null) ...<Widget>[
          const SizedBox(height: 4),
          questionSnap,
        ],
        if (answerSnaps.isNotEmpty) ...<Widget>[
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, children: answerSnaps),
        ],
        const SizedBox(height: 6),
      ],
    ];
  }

  /// The question as printed on the paper.
  Widget? _questionSnap() {
    final PaperSnaps? snaps = assessment.paperSnaps;
    final PaperSnap? snap = snaps?.questions[question.questionId];
    final ExamPage? page = snap == null ? null : snaps!.page(snap.pageNumber);
    final String? image = page?.imagePath;
    if (snap == null || page == null || image == null) return null;
    return PageSnap(
      key: Key('question-snap-${question.questionId}'),
      imagePath: image,
      pageWidth: page.width,
      pageHeight: page.height,
      box: snap.box,
      height: 110,
      maxWidth: 720,
      caption: 'Question paper, page ${snap.pageNumber}',
    );
  }

  /// The answer as written: on each of its pages, from its first line to its
  /// last, across the page.
  List<Widget> _answerSnaps(StudentAnswer answer) {
    final Map<int, ({ExamPage page, double top, double bottom})> byPage =
        <int, ({ExamPage page, double top, double bottom})>{};
    for (final String id in <String>{...answer.regionIds, ...answer.visualRegionIds}) {
      final PageRegion? region = assessment.region(id);
      final ExamPage? page = region == null ? null : assessment.answerSheet.page(region.pageId);
      if (region == null || page == null || page.imagePath == null) continue;
      final ({ExamPage page, double top, double bottom})? seen = byPage[page.pageNumber];
      byPage[page.pageNumber] = (
        page: page,
        top: seen == null ? region.box.y : (seen.top < region.box.y ? seen.top : region.box.y),
        bottom: seen == null ? region.box.bottom : (seen.bottom > region.box.bottom ? seen.bottom : region.box.bottom),
      );
    }
    final List<int> pages = byPage.keys.toList()..sort();
    return <Widget>[
      for (final int number in pages)
        if (byPage[number] case final ({ExamPage page, double top, double bottom}) part)
          PageSnap(
            key: Key('answer-snap-${question.questionId}-p$number'),
            imagePath: part.page.imagePath!,
            pageWidth: part.page.width,
            pageHeight: part.page.height,
            box: NormalizedBox(
              x: 0,
              y: (part.top - 0.006).clamp(0.0, 1.0),
              width: 1,
              height: ((part.bottom - part.top) + 0.012).clamp(0.01, 1.0),
            ),
            height: 160,
            maxWidth: pages.length == 1 ? 720 : 340,
            caption: 'Answer sheet, page $number',
          ),
    ];
  }

  String _choiceText(QuestionChoice choice) {
    if (choice.instruction.isNotEmpty) return choice.instruction;
    return choice.options
        .map((List<String> option) => option
            .map((String id) => assessment.questionPaper.byId(id)?.displayNumber ?? id)
            .join(' + '))
        .join(' or ');
  }

  static String _method(AlignmentMethod method) => switch (method) {
        AlignmentMethod.label => 'by its label',
        AlignmentMethod.continuation => 'continued from the page before',
        AlignmentMethod.parentLabel => 'by its parent label',
        AlignmentMethod.inferredSubPart => 'sub-part worked out',
        AlignmentMethod.soleQuestion => 'only question',
        AlignmentMethod.teacher => 'set by you',
      };

  /// "page 2", "pages 2–5", "pages 2, 4–5".
  static String _pages(List<int> pages) {
    final List<int> sorted = pages.toSet().toList()..sort();
    if (sorted.isEmpty) return 'no page';
    final List<String> runs = <String>[];
    int start = sorted.first, end = sorted.first;
    for (final int p in sorted.skip(1)) {
      if (p == end + 1) {
        end = p;
        continue;
      }
      runs.add(start == end ? '$start' : '$start–$end');
      start = end = p;
    }
    runs.add(start == end ? '$start' : '$start–$end');
    return '${sorted.length == 1 ? 'page' : 'pages'} ${runs.join(', ')}';
  }
}

/// The answer's lines, each with its page, misspellings underlined and
/// struck words struck.
class _AnswerText extends StatelessWidget {
  const _AnswerText({required this.items});

  final List<TextEvidenceItem> items;

  @override
  Widget build(BuildContext context) {
    final AppColors c = context.colors;
    final TextStyle base = Theme.of(context).textTheme.bodyMedium!;
    int? lastPage;
    final List<Widget> lines = <Widget>[];
    for (final TextEvidenceItem item in items) {
      final String raw = (item.rawText.isNotEmpty ? item.rawText : item.text).trim();
      if (raw.isEmpty) continue;
      final bool drawing = item.type == RegionType.diagram;
      final String shown = drawing ? _flow(raw) : raw;
      if (item.pageNumber != lastPage) {
        lines.add(Padding(
          padding: EdgeInsets.only(top: lastPage == null ? 0 : 6, bottom: 2),
          child: Text('Page ${item.pageNumber}', style: context.text.caption.copyWith(color: c.textFaint)),
        ));
        lastPage = item.pageNumber;
      }
      final bool weak = item.confidence < 0.5;
      lines.add(Padding(
        padding: const EdgeInsets.only(bottom: 2),
        child: Text.rich(
          TextSpan(
            children: <InlineSpan>[
              if (drawing)
                TextSpan(text: 'Diagram: ', style: context.text.caption.copyWith(fontWeight: FontWeight.w600)),
              if (weak)
                TextSpan(
                  text: 'not in the reader\'s text — check reading: ',
                  style: context.text.caption.copyWith(color: c.warning),
                ),
              ..._spans(shown, item.uncertainSpans, base, c),
            ],
          ),
          style: base.copyWith(color: item.possiblyStruck ? c.textMuted : null),
        ),
      ));
    }
    return SelectionArea(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: lines));
  }

  /// A flowchart's boxes in order — `Sensor → Processor → Actuator` — from
  /// the reader's Mermaid text; other drawings as described.
  static String _flow(String text) {
    final List<String> boxes = <String>[];
    for (final RegExpMatch m in RegExp(r'[\[\(\{]+"?([^\]\)\}"]+)"?[\]\)\}]+').allMatches(text)) {
      final String label = m.group(1)!.replaceAll(RegExp(r'<br\s*/?>'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
      if (label.isNotEmpty && !boxes.contains(label)) boxes.add(label);
    }
    return boxes.isEmpty ? text.replaceAll(RegExp(r'\s+'), ' ') : boxes.join(' → ');
  }

  /// [text] with `~~struck~~` words struck through and [flags] underlined.
  static List<InlineSpan> _spans(String text, List<UncertainSpan> flags, TextStyle base, AppColors c) {
    final List<({int start, int end, bool struck})> marks = <({int start, int end, bool struck})>[];
    for (final RegExpMatch m in RegExp(r'~~(.+?)~~').allMatches(text)) {
      marks.add((start: m.start, end: m.end, struck: true));
    }
    int from = 0;
    for (final UncertainSpan flag in flags) {
      final String word = flag.text.trim();
      if (word.isEmpty || word.length > 40) continue;
      final int at = text.indexOf(word, from);
      if (at < 0) continue;
      if (!marks.any((({int start, int end, bool struck}) m) => at < m.end && m.start < at + word.length)) {
        marks.add((start: at, end: at + word.length, struck: false));
      }
      from = at + word.length;
    }
    marks.sort((({int start, int end, bool struck}) a, ({int start, int end, bool struck}) b) => a.start.compareTo(b.start));
    final List<InlineSpan> out = <InlineSpan>[];
    int at = 0;
    for (final ({int start, int end, bool struck}) m in marks) {
      if (m.start < at) continue;
      if (m.start > at) out.add(TextSpan(text: text.substring(at, m.start)));
      if (m.struck) {
        out.add(TextSpan(
          text: text.substring(m.start + 2, m.end - 2),
          style: TextStyle(decoration: TextDecoration.lineThrough, color: c.textMuted),
        ));
      } else {
        out.add(TextSpan(
          text: text.substring(m.start, m.end),
          style: TextStyle(
            decoration: TextDecoration.underline,
            decorationColor: c.warning,
            decorationThickness: 2,
            backgroundColor: c.warningFill,
          ),
        ));
      }
      at = m.end;
    }
    if (at < text.length) out.add(TextSpan(text: text.substring(at)));
    return out;
  }
}

class _LooseWriting extends StatelessWidget {
  const _LooseWriting({required this.regionId, required this.assessment});

  final String regionId;
  final ExamAssessment assessment;

  @override
  Widget build(BuildContext context) {
    final int? page = assessment.region(regionId)?.pageNumber;
    final HandwritingEvidence? reading = assessment.evidence.handwriting[regionId];
    final String text = reading?.effectiveText ?? assessment.region(regionId)?.detectedText ?? '(no text)';
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: context.colors.surface,
        border: Border.all(color: context.colors.warningBorder),
        borderRadius: BorderRadius.circular(AppTheme.controlRadius),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _Chip(text: page == null ? 'page ?' : 'page $page', tone: ToneKind.warning),
          const SizedBox(width: 10),
          Expanded(child: SelectableText(text, style: Theme.of(context).textTheme.bodyMedium)),
        ],
      ),
    );
  }
}

class _Warnings extends StatefulWidget {
  const _Warnings({required this.warnings});

  final List<String> warnings;

  @override
  State<_Warnings> createState() => _WarningsState();
}

class _WarningsState extends State<_Warnings> {
  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final List<String> shown = _all ? widget.warnings : widget.warnings.take(4).toList();
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
      decoration: BoxDecoration(
        color: context.colors.surfaceMuted,
        border: Border.all(color: context.colors.border),
        borderRadius: BorderRadius.circular(AppTheme.controlRadius),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text('Notes from reading and mapping (${widget.warnings.length})',
              style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 6),
          for (final String w in shown)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: SelectableText('• $w', style: context.text.caption),
            ),
          if (widget.warnings.length > shown.length || _all)
            TextButton(
              onPressed: () => setState(() => _all = !_all),
              child: Text(_all ? 'Show fewer' : 'Show all ${widget.warnings.length}'),
            ),
        ],
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.text, required this.tone, this.strong = false});

  final String text;
  final ToneKind tone;
  final bool strong;

  @override
  Widget build(BuildContext context) {
    final Tone t = context.colors.tone(tone);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: t.fill,
        border: Border.all(color: t.border),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        text,
        style: context.text.caption.copyWith(
          color: t.foreground,
          fontWeight: strong ? FontWeight.w700 : FontWeight.w500,
        ),
      ),
    );
  }
}
