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
import 'package:exam_corrector/models/question_result.dart';
import 'package:exam_corrector/domain/teacher_review.dart';
import 'package:exam_corrector/features/marking_style/ui/strictness_switch.dart';
import 'package:exam_corrector/marking/rubric/rubric.dart';
import 'package:exam_corrector/marking/rubric/strictness.dart';
import 'package:exam_corrector/marking/script/marker/keyed_mcq_marker.dart';
import 'package:exam_corrector/models/correction_result.dart';
import 'package:exam_corrector/models/section_totals.dart';
import 'package:exam_corrector/shared/ui/ui.dart';

/// The result of a run, as a teacher reads a marked paper: section by
/// section, a line per question with its mark, and the total pinned at the
/// foot. A question opens in place to show the question, the student's
/// answer, the key points found or missed, the checker's verdict and the
/// snaps.
///
/// Before marking (or when marking stopped) the same list shows where each
/// answer was found, without marks.
class MappingView extends StatefulWidget {
  const MappingView({
    super.key,
    required this.assessment,
    this.reviews = const TeacherReviewBook(),
    this.onOpenPages,
    this.onRemark,
    this.summary,
    this.strictness,
    this.onStrictness,
  });

  final ExamAssessment assessment;

  /// The teacher's changes to marks, counted in every total.
  final TeacherReviewBook reviews;

  /// Opens the page viewer with every region outlined.
  final VoidCallback? onOpenPages;

  /// Marks the script again, when marking stopped.
  final VoidCallback? onRemark;

  /// The paper's marking mode, shown with a switch on the total; null hides
  /// it.
  final MarkingStrictness? strictness;

  /// Marks the paper in another mode; null while that cannot be changed.
  final ValueChanged<MarkingStrictness>? onStrictness;

  /// One line saying what was mapped, shown while the script is not marked.
  final String? summary;

  /// Below this a mapping is shown for the teacher to check.
  static const double unsureBelow = 0.8;

  @override
  State<MappingView> createState() => _MappingViewState();
}

class _MappingViewState extends State<MappingView> {
  // Desktop attaches no primary scroll controller, so the list and its
  // scrollbar share one.
  final ScrollController _scroll = ScrollController();

  /// Sections folded away, by short name, and questions opened.
  final Set<String> _collapsed = <String>{};
  final Set<String> _open = <String>{};

  /// The pinned total's height, measured, so the last row scrolls clear.
  double _total = 96;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _toggle(Set<String> set, String id) => setState(() => set.contains(id) ? set.remove(id) : set.add(id));

  @override
  Widget build(BuildContext context) {
    final ExamAssessment assessment = widget.assessment;
    final QuestionPaper paper = assessment.questionPaper;
    final CorrectionResult? result = assessment.result;
    final List<SectionTotal> sections = result != null
        ? SectionTotal.of(result, widget.reviews, paper)
        : SectionTotal.ofPaper(paper);

    Widget row(String questionId) {
      final Question? question = paper.byId(questionId);
      if (question == null) return const SizedBox.shrink();
      return _QuestionRow(
        question: question,
        assessment: assessment,
        result: result?.question(questionId),
        reviews: widget.reviews,
        open: _open.contains(questionId),
        onToggle: () => _toggle(_open, questionId),
      );
    }

    final List<Widget> rows = <Widget>[
      if (result == null)
        InfoBanner(
          icon: Icons.pause_circle_outline,
          tone: ToneKind.warning,
          title: widget.summary ?? 'Scanned and mapped — not marked yet',
          body: assessment.job.error ??
              'Everything read from the paper is kept. Each question shows where its answer was found.',
          action: widget.onRemark == null
              ? null
              : OutlinedButton(onPressed: widget.onRemark, child: const Text('Resume marking')),
        ),
      if (assessment.warnings.isNotEmpty) _Notes(warnings: assessment.warnings),
    ];
    if (sections.isEmpty) {
      rows.addAll(paper.markable.map((Question q) => row(q.questionId)));
    } else {
      for (final SectionTotal section in sections) {
        final bool collapsed = _collapsed.contains(section.shortName);
        rows.add(_SectionHeader(
          section: section,
          marked: result != null,
          collapsed: collapsed,
          onToggle: () => _toggle(_collapsed, section.shortName),
        ));
        if (!collapsed) rows.addAll(section.questionIds.map(row));
      }
    }
    rows.addAll(_leftOut(context, assessment));

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        // The total stays pinned in view, unless the pane is too short.
        final bool pinTotal = result != null && constraints.maxHeight >= 300;
        final Widget? total = result == null
            ? null
            : _TotalBar(
                result: result,
                reviews: widget.reviews,
                sections: sections,
                strictness: widget.strictness,
                onStrictness: widget.onStrictness,
              );
        final List<Widget> items = <Widget>[
          ...rows,
          if (total != null && !pinTotal) Padding(padding: const EdgeInsets.only(top: 10), child: total),
        ];
        final Widget list = Scrollbar(
          controller: _scroll,
          thumbVisibility: true,
          child: ListView.builder(
            key: const Key('mapping-view'),
            controller: _scroll,
            padding: EdgeInsets.fromLTRB(16, 72, 16, pinTotal ? _total + 24 : 24),
            itemCount: items.length,
            itemBuilder: (BuildContext context, int index) => items[index],
          ),
        );
        if (!pinTotal) return list;
        return Stack(
          children: <Widget>[
            Positioned.fill(child: RepaintBoundary(child: list)),
            Positioned(
              left: 16,
              right: 16,
              bottom: 12,
              child: MeasureSize(
                onSize: (Size size) {
                  if (mounted && size.height != _total) setState(() => _total = size.height);
                },
                child: total!,
              ),
            ),
          ],
        );
      },
    );
  }

  /// Writing placed under no question, and ink only the spelling check
  /// read: for the teacher to look at on the page.
  List<Widget> _leftOut(BuildContext context, ExamAssessment assessment) {
    final List<String> loose = assessment.alignment.unassignedRegionIds;
    final List<PageRegion> checkOnly = <PageRegion>[
      for (final ExamPage p in assessment.answerSheet.pages)
        for (final PageRegion r in p.regions)
          if (r.origin == RegionOrigin.checkOnly && (r.detectedText ?? '').trim().isNotEmpty) r,
    ];
    return <Widget>[
      if (loose.isNotEmpty) ...<Widget>[
        const _ListHeading('Writing not placed under any question'),
        for (final String id in loose) _LooseWriting(regionId: id, assessment: assessment),
      ],
      if (checkOnly.isNotEmpty) ...<Widget>[
        const _ListHeading('Ink the reader left out — check on the page'),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
          child: Text(
            'Only the spelling check saw these. Most are examiner\'s ticks or marks, or the edge of the facing '
            'page; if one is the student\'s writing, it is missing from the answer above.',
            style: context.text.caption,
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            children: <Widget>[
              for (final PageRegion r in checkOnly)
                _Chip(text: 'p${r.pageNumber}: ${r.detectedText!.trim()}', tone: ToneKind.neutral),
            ],
          ),
        ),
      ],
    ];
  }
}

/// A plain heading for the lists after the sections.
class _ListHeading extends StatelessWidget {
  const _ListHeading(this.title);

  final String title;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 16, 4, 8),
        child: Text(title, style: Theme.of(context).textTheme.titleSmall),
      );
}

/// A section's heading: its name, its instructions, and what it scored.
class _SectionHeader extends StatelessWidget {
  const _SectionHeader({
    required this.section,
    required this.marked,
    required this.collapsed,
    required this.onToggle,
  });

  final SectionTotal section;
  final bool marked;
  final bool collapsed;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final String marks = marked
        ? '${formatMarks(section.awarded)} / ${formatMarks(section.maximum)}'
        : '${formatMarks(section.maximum)} marks';
    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 6),
      child: Material(
        color: context.colors.surfaceMuted,
        borderRadius: BorderRadius.circular(AppTheme.controlRadius),
        child: InkWell(
          key: ValueKey<String>('section-${section.shortName}'),
          onTap: onToggle,
          borderRadius: BorderRadius.circular(AppTheme.controlRadius),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            child: Row(
              children: <Widget>[
                Icon(collapsed ? Icons.chevron_right : Icons.expand_more, size: 18),
                const SizedBox(width: 6),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        '${section.title}  ·  ${section.questionIds.length} '
                        'question${section.questionIds.length == 1 ? '' : 's'}',
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall,
                      ),
                      if (section.instructions.isNotEmpty)
                        Text(
                          section.instructions.replaceAll('\n', ' '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.text.caption,
                        ),
                    ],
                  ),
                ),
                if (section.toReview > 0) ...<Widget>[
                  StatusPill(
                    label: '${section.toReview} to check',
                    icon: Icons.flag_outlined,
                    tone: ToneKind.warning,
                    dense: true,
                  ),
                  const SizedBox(width: 10),
                ],
                if (marked) ...<Widget>[
                  SizedBox(
                    width: 70,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(3),
                      child: LinearProgressIndicator(
                        value: section.fraction,
                        minHeight: 5,
                        backgroundColor: context.colors.track,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                ],
                Text(
                  marks,
                  key: ValueKey<String>('section-total-${section.shortName}'),
                  style: theme.textTheme.titleSmall,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One question: a line with its mark, opening in place to everything
/// behind the mark.
class _QuestionRow extends StatefulWidget {
  const _QuestionRow({
    required this.question,
    required this.assessment,
    required this.result,
    required this.reviews,
    required this.open,
    required this.onToggle,
  });

  final Question question;
  final ExamAssessment assessment;
  final QuestionResult? result;
  final TeacherReviewBook reviews;
  final bool open;
  final VoidCallback onToggle;

  @override
  State<_QuestionRow> createState() => _QuestionRowState();
}

class _QuestionRowState extends State<_QuestionRow> {
  /// The snaps are shown only when the teacher opens them, question by
  /// question.
  bool _snapsOpen = false;

  Question get question => widget.question;
  ExamAssessment get assessment => widget.assessment;

  @override
  Widget build(BuildContext context) {
    final AppColors c = context.colors;
    final ThemeData theme = Theme.of(context);
    final QuestionResult? result = widget.result;
    final StudentAnswer? answer = assessment.answers[question.questionId];
    final QuestionAlignment? alignment = assessment.alignment.alignments[question.questionId];
    final bool answered = answer != null && !answer.isEmpty;
    final bool unsure = alignment != null && alignment.confidence < MappingView.unsureBelow;
    final bool counted = result?.counted ?? true;

    final String line = result != null
        ? (counted ? result.evaluation : result.choiceNote)
        : answered
            ? <String>[
                _pages(answer.pages),
                if (alignment != null) ...alignment.methods.toSet().map(_method),
                if (alignment != null) '${(alignment.confidence * 100).round()}% sure',
              ].join(' · ')
            : 'Not answered';

    final Widget? pill = _pill(result, unsure: unsure);
    final Widget header = InkWell(
      key: ValueKey<String>('question-row-${question.questionId}'),
      onTap: widget.onToggle,
      borderRadius: BorderRadius.circular(AppTheme.controlRadius),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        child: Row(
          children: <Widget>[
            SizedBox(
              width: 110,
              child: Text('Question ${question.displayNumber}',
                  style: theme.textTheme.titleMedium, overflow: TextOverflow.ellipsis),
            ),
            Expanded(
              child: Text(line, maxLines: 1, overflow: TextOverflow.ellipsis, style: context.text.caption),
            ),
            const SizedBox(width: 10),
            if (pill != null) ...<Widget>[pill, const SizedBox(width: 10)],
            if (result != null)
              MarksBadge(
                key: Key('mark-${question.questionId}'),
                awarded: widget.reviews.finalMarks(result),
                maximum: result.maximumMarks,
              )
            else if (question.maximumMarks != null)
              Text('${formatMarks(question.maximumMarks!)} mark${question.maximumMarks == 1 ? '' : 's'}',
                  style: context.text.caption),
            const SizedBox(width: 4),
            Icon(widget.open ? Icons.expand_less : Icons.expand_more, size: 18, color: c.textMuted),
          ],
        ),
      ),
    );

    final Widget row = Padding(
      key: Key('mapping-q-${question.questionId}'),
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: c.surface,
        shape: RoundedRectangleBorder(
          side: BorderSide(color: widget.open ? c.primaryBorder : c.border),
          borderRadius: BorderRadius.circular(AppTheme.controlRadius),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            header,
            if (widget.open)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                child: _details(context, result, answer, alignment, unsure: unsure),
              ),
          ],
        ),
      ),
    );
    return counted ? row : Opacity(opacity: 0.6, child: row);
  }

  /// What the line says about the mark: not counted, to check, checked.
  Widget? _pill(QuestionResult? result, {required bool unsure}) {
    if (result == null) {
      return unsure
          ? const StatusPill(label: 'Unsure', icon: Icons.help_outline, tone: ToneKind.warning, dense: true)
          : null;
    }
    if (!result.counted) return const StatusPill(label: 'Not counted', icon: Icons.alt_route, dense: true);
    final MarkCheck? check = result.check;
    if (check?.outcome == CheckOutcome.disagree) {
      return StatusPill(
        label: 'Check',
        icon: Icons.report_outlined,
        tone: ToneKind.warning,
        dense: true,
        tooltip: 'The marker and the checker disagree — open it to see why.',
      );
    }
    if (result.needsReview) {
      return const StatusPill(label: 'Review', icon: Icons.flag_outlined, tone: ToneKind.warning, dense: true);
    }
    if (check != null) {
      return StatusPill(
        label: 'Checked',
        icon: Icons.verified_outlined,
        tone: ToneKind.success,
        dense: true,
        tooltip: check.outcome == CheckOutcome.remarked
            ? 'The checker disagreed; the marker looked again and they now agree.'
            : 'A second model checked this mark and agrees.',
      );
    }
    if (result.model == KeyedMcqMarker.markedBy) {
      return const StatusPill(label: 'From the key', icon: Icons.key_outlined, dense: true);
    }
    return null;
  }

  /// Everything behind the mark: the question, the answer as read, where it
  /// was found, and the marking.
  Widget _details(
    BuildContext context,
    QuestionResult? result,
    StudentAnswer? answer,
    QuestionAlignment? alignment, {
    required bool unsure,
  }) {
    final bool answered = answer != null && !answer.isEmpty;
    final QuestionChoice? choice = assessment.questionPaper.choiceWithOption(question.questionId);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          question.questionText.isEmpty ? '(no question text)' : question.questionText,
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        if (choice != null) ...<Widget>[
          const SizedBox(height: 4),
          Text('Choice: ${_choiceText(choice)}', style: context.text.caption),
        ],
        if (question.hasMarkScheme) ...<Widget>[
          const SizedBox(height: 4),
          Text('Scheme: ${question.markScheme}', style: context.text.caption),
        ],
        const SizedBox(height: 8),
        if (result != null && answered) ...<Widget>[
          _MarkPanel(result: result),
          const SizedBox(height: 10),
        ],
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
                _Chip(
                  text: '${answer.diagrams.length} diagram${answer.diagrams.length == 1 ? '' : 's'}',
                  tone: ToneKind.neutral,
                ),
            ],
          ),
          if (alignment != null && alignment.notes.isNotEmpty) ...<Widget>[
            const SizedBox(height: 4),
            for (final String note in alignment.notes) Text(note, style: context.text.caption),
          ],
          const SizedBox(height: 8),
          Text("Student's answer, as read", style: context.text.caption.copyWith(fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          _AnswerText(items: answer.textEvidence),
        ],
      ],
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

/// Things reading and marking want the teacher to know, folded away.
class _Notes extends StatelessWidget {
  const _Notes({required this.warnings});

  final List<String> warnings;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: context.colors.surfaceMuted,
        border: Border.all(color: context.colors.border),
        borderRadius: BorderRadius.circular(AppTheme.controlRadius),
      ),
      child: ExpansionTile(
        key: const Key('processing-notes'),
        dense: true,
        shape: const Border(),
        tilePadding: const EdgeInsets.symmetric(horizontal: 12),
        childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
        leading: Icon(Icons.info_outline, size: 16, color: context.colors.textMuted),
        title: Text('Processing notes (${warnings.length})', style: Theme.of(context).textTheme.titleSmall),
        children: <Widget>[
          for (final String warning in warnings)
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.only(bottom: 3),
                child: SelectableText('• $warning', style: context.text.caption),
              ),
            ),
        ],
      ),
    );
  }
}

/// Awarded out of maximum, coloured by how much was earned.
class MarksBadge extends StatelessWidget {
  const MarksBadge({super.key, required this.awarded, required this.maximum});

  final double awarded;
  final double maximum;

  @override
  Widget build(BuildContext context) {
    final bool full = maximum > 0 && awarded >= maximum - 1e-9;
    final bool none = awarded <= 0;
    final Tone tone = context.colors.tone(full
        ? ToneKind.success
        : none
            ? ToneKind.danger
            : ToneKind.warning);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: tone.fill,
        border: Border.all(color: tone.border),
        borderRadius: BorderRadius.circular(AppTheme.controlRadius),
      ),
      child: Text(
        '${formatMarks(awarded)} / ${formatMarks(maximum)}',
        style: context.text.mark.copyWith(color: tone.foreground),
      ),
    );
  }
}

/// The paper's total, pinned at the foot: the marks, section by section, who
/// marked and checked, and the percentage.
class _TotalBar extends StatelessWidget {
  const _TotalBar({
    required this.result,
    required this.reviews,
    required this.sections,
    this.strictness,
    this.onStrictness,
  });

  final CorrectionResult result;
  final TeacherReviewBook reviews;
  final List<SectionTotal> sections;
  final MarkingStrictness? strictness;
  final ValueChanged<MarkingStrictness>? onStrictness;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final double total = reviews.finalTotal(result);
    final double fraction =
        result.maximumTotalMarks > 0 ? (total / result.maximumTotalMarks).clamp(0.0, 1.0) : 0.0;
    final int toCheck = reviews.outstanding(result);
    String short(String model) => model.split('/').last;
    final Set<String> checkers = <String>{
      for (final QuestionResult q in result.questions)
        if (q.check case final MarkCheck check when check.model.isNotEmpty) short(check.model),
    };
    final String by = <String>[
      if (result.strictness.isNotEmpty) 'Marked as ${MarkingStrictness.fromWire(result.strictness).label}',
      if (result.model.isNotEmpty) 'by ${result.model.split(', ').map(short).join(', ')}',
      if (checkers.isNotEmpty) 'checked by ${checkers.join(', ')}',
    ].join(' · ');
    final MarkingStrictness? mode = strictness;

    return Frosted(
      key: const Key('total-bar'),
      tint: context.colors.primarySoft,
      radius: AppTheme.fieldRadius,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final bool showBar = constraints.maxWidth >= 560;
            final Widget totals = Row(
              children: <Widget>[
                Flexible(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        'Total marks: ${formatMarks(total)} / ${formatMarks(result.maximumTotalMarks)}',
                        key: const Key('total-marks'),
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleLarge?.copyWith(fontSize: 18),
                      ),
                      if (sections.isNotEmpty)
                        Text(
                          sections
                              .map((SectionTotal s) =>
                                  '${s.shortName} ${formatMarks(s.awarded)}/${formatMarks(s.maximum)}')
                              .join('   ·   '),
                          key: const Key('section-breakdown'),
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall,
                        ),
                      if (by.isNotEmpty)
                        Text(by, overflow: TextOverflow.ellipsis, style: context.text.caption),
                      if (reviews.overrideCount > 0 || toCheck > 0)
                        Text(
                          <String>[
                            if (reviews.overrideCount > 0)
                              '${reviews.overrideCount} changed by you · AI total ${formatMarks(result.totalMarks)}',
                            if (toCheck > 0) '$toCheck to check',
                          ].join('   ·   '),
                          style: context.text.caption.copyWith(color: context.colors.warning),
                        ),
                    ],
                  ),
                ),
                if (showBar) ...<Widget>[
                  const SizedBox(width: 16),
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(3),
                      child: LinearProgressIndicator(
                        value: fraction,
                        minHeight: 6,
                        backgroundColor: context.colors.track,
                      ),
                    ),
                  ),
                ] else
                  const Spacer(),
                const SizedBox(width: 16),
                Text(
                  'Percentage: ${formatPercentage(reviews.finalPercentage(result))}',
                  key: const Key('total-percentage'),
                  style: theme.textTheme.titleLarge?.copyWith(fontSize: 18, color: context.colors.primary),
                ),
              ],
            );
            if (mode == null) return totals;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Flexible(
                      child: Text('Marking strictness', overflow: TextOverflow.ellipsis, style: context.text.caption),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      flex: 2,
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: StrictnessSwitch(selected: mode, onChanged: onStrictness, compact: true),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                totals,
              ],
            );
          },
        ),
      ),
    );
  }
}


class _Chip extends StatelessWidget {
  const _Chip({required this.text, required this.tone});

  final String text;
  final ToneKind tone;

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
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }
}

/// One question's marking: the key points, the feedback, the checker's
/// verdict and the suggested spelling deduction.
class _MarkPanel extends StatelessWidget {
  const _MarkPanel({required this.result});

  final QuestionResult result;

  @override
  Widget build(BuildContext context) {
    final AppColors c = context.colors;
    final TextStyle caption = context.text.caption;
    final MarkCheck? check = result.check;
    final SpellingSuggestion? spelling = result.spelling;
    final List<String> otherReasons = <String>[
      for (final String reason in result.reviewReasons)
        if (!reason.startsWith('Check — the marker and the checker')) reason,
    ];
    return Container(
      key: Key('marking-${result.questionId}'),
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(
        color: c.surfaceMuted,
        border: Border.all(color: c.border),
        borderRadius: BorderRadius.circular(AppTheme.controlRadius),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          for (final MarkingPoint point in result.markingPoints)
            _PointRow(
              point: point,
              checkerLevel: switch (check?.checkerLevels[point.id]) {
                final String c when c != point.level && (check?.disputed.contains(point.id) ?? false) => c,
                _ => null,
              },
            ),
          if (result.evaluation.trim().isNotEmpty) ...<Widget>[
            const SizedBox(height: 4),
            Text(result.evaluation.trim(), style: caption.copyWith(color: c.text)),
          ],
          for (final String adjustment in result.adjustments) ...<Widget>[
            const SizedBox(height: 2),
            Text(adjustment, style: caption),
          ],
          if (!result.counted && result.choiceNote.isNotEmpty) ...<Widget>[
            const SizedBox(height: 4),
            Text('Not counted: ${result.choiceNote}', style: caption),
          ],
          if (check != null) ...<Widget>[
            const SizedBox(height: 6),
            _CheckLine(check: check, result: result),
          ],
          if (spelling != null) ...<Widget>[
            const SizedBox(height: 6),
            Text(
              key: Key('spelling-${result.questionId}'),
              'Spelling: ${spelling.words.length} possibly misspelt '
              '(${spelling.words.take(6).join(', ')}${spelling.words.length > 6 ? ', …' : ''}) — '
              'suggest −${formatMarks(spelling.deduction)} of at most ${formatMarks(spelling.maximum)}. '
              'Not counted until you confirm.',
              style: caption.copyWith(color: c.warning),
            ),
          ],
          if (result.needsReview && otherReasons.isNotEmpty) ...<Widget>[
            const SizedBox(height: 6),
            for (final String reason in otherReasons) Text('• $reason', style: caption),
          ],
        ],
      ),
    );
  }
}

/// A key point: its level, its marks by the rule, the student's words that
/// show it and why — or a correct point credited outside the key.
class _PointRow extends StatelessWidget {
  const _PointRow({required this.point, this.checkerLevel});

  final MarkingPoint point;

  /// What the checker judged the point, when it judged differently.
  final String? checkerLevel;

  @override
  Widget build(BuildContext context) {
    final AppColors c = context.colors;
    final PointLevel? level = PointLevel.fromWire(point.level);
    final ToneKind tone = switch (level) {
      PointLevel.full => ToneKind.success,
      PointLevel.most || PointLevel.some => ToneKind.warning,
      PointLevel.none => ToneKind.danger,
      null => point.marks >= point.marksAvailable - 1e-9 && point.marks > 0
          ? ToneKind.success
          : point.marks <= 0
              ? ToneKind.danger
              : ToneKind.warning,
    };
    final String label = level?.label ??
        (tone == ToneKind.success
            ? 'Full'
            : tone == ToneKind.danger
                ? 'None'
                : 'Part');
    final TextStyle caption = context.text.caption;
    return Padding(
      key: Key('point-${point.id}'),
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 52,
            child: Align(alignment: Alignment.centerLeft, child: _Chip(text: label, tone: tone)),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text.rich(
                  TextSpan(
                    style: caption.copyWith(color: c.text),
                    children: <InlineSpan>[
                      if (point.extra)
                        TextSpan(text: 'Outside the key: ', style: TextStyle(color: c.primary, fontWeight: FontWeight.w600))
                      else if (point.id.isNotEmpty)
                        TextSpan(text: '${point.id}  ', style: TextStyle(color: c.textMuted, fontWeight: FontWeight.w600)),
                      TextSpan(text: point.criterion),
                    ],
                  ),
                ),
                if (point.note.isNotEmpty)
                  Text('"${point.note}"', style: caption.copyWith(fontStyle: FontStyle.italic)),
                if (point.reason.isNotEmpty) Text(point.reason, style: caption.copyWith(color: c.textFaint)),
                if (checkerLevel != null)
                  Text('The checker judged it ${PointLevel.fromWire(checkerLevel)?.label ?? checkerLevel}.',
                      style: caption.copyWith(color: c.warning)),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Tooltip(
            message: level == null
                ? 'Marks for this point'
                : '${level.label} = ${(level.fraction * 100).round()}% of ${formatMarks(point.marksAvailable)}',
            child: Text('${formatMarks(point.marks)} / ${formatMarks(point.marksAvailable)}',
                style: caption.copyWith(fontWeight: FontWeight.w600)),
          ),
        ],
      ),
    );
  }
}

/// What the checker made of the mark.
class _CheckLine extends StatelessWidget {
  const _CheckLine({required this.check, required this.result});

  final MarkCheck check;
  final QuestionResult result;

  @override
  Widget build(BuildContext context) {
    final AppColors c = context.colors;
    final String checker = check.model.split('/').last;
    final String of = formatMarks(result.maximumMarks);
    final (IconData icon, Color color, String text) = switch (check.outcome) {
      CheckOutcome.agreed => (
          Icons.verified_outlined,
          c.success,
          'Checked by $checker: agrees (${formatMarks(check.checkerMarks)} / $of).',
        ),
      CheckOutcome.remarked => (
          Icons.published_with_changes,
          c.success,
          'Checked by $checker: it judged ${check.disputed.join(', ')} differently; the marker looked again '
              '(${formatMarks(check.markerFirst ?? result.awardedMarks)} → ${formatMarks(result.awardedMarks)}) '
              'and they now agree.',
        ),
      CheckOutcome.disagree => (
          Icons.report_outlined,
          c.warning,
          'Check — the marker gave ${formatMarks(result.awardedMarks)}, $checker would give '
              '${formatMarks(check.checkerMarks)} / $of. ${check.reason}',
        ),
    };
    return Row(
      key: Key('check-${result.questionId}'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Icon(icon, size: 15, color: color),
        const SizedBox(width: 6),
        Expanded(child: Text(text.trim(), style: context.text.caption.copyWith(color: color))),
      ],
    );
  }
}
