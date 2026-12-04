import 'dart:math' as math;

import 'package:pdfrx_engine/pdfrx_engine.dart';

import 'package:exam_corrector/domain/geometry.dart';
import 'package:exam_corrector/domain/paper_snaps.dart';
import 'package:exam_corrector/domain/question_paper.dart';
import 'package:exam_corrector/marking/script/pages.dart';

/// Finds each question on a question paper that has its own text, from the
/// position of every character the PDF holds.
///
/// A question is found by its wording, in paper order: the snap runs from
/// its first line to its last, across the whole page width so the number
/// and the marks column come with it.
class PaperLocator {
  const PaperLocator();

  static const String version = 'paper-locate:v1';

  /// Space kept above and below a question's rows, as a share of the page.
  static const double pad = 0.006;

  Future<Map<String, PaperSnap>> locate(String pdfPath, QuestionPaper paper) async {
    await PageRenderer.ready();
    final PdfDocument document = await PdfDocument.openFile(pdfPath);
    try {
      final List<_PageText> pages = <_PageText>[];
      for (final PdfPage page in document.pages) {
        final PdfPageRawText? raw = await page.loadText();
        pages.add(_PageText.of(page.pageNumber, page.width, page.height, raw));
      }
      return locateIn(pages.map((_PageText p) => p.asInput).toList(), paper);
    } finally {
      await document.dispose();
    }
  }

  /// The same search on text already taken from the PDF (for tests).
  Map<String, PaperSnap> locateIn(List<PageTextInput> input, QuestionPaper paper) {
    final List<_PageText> pages = <_PageText>[for (final PageTextInput p in input) _PageText.fromInput(p)];
    final Map<String, PaperSnap> found = <String, PaperSnap>{};
    final List<({String id, int page, double top, double? bottom})> starts =
        <({String id, int page, double top, double? bottom})>[];
    int page = 0;
    int from = 0;
    for (final Question question in paper.markable) {
      final String key = _squash(question.questionText);
      if (key.isEmpty) continue;
      final String probe = key.length > 40 ? key.substring(0, 40) : key;
      // In paper order: from where the last question was found, then on.
      for (int p = page; p < pages.length; p++) {
        final _PageText text = pages[p];
        final int at = text.squashed.indexOf(probe, p == page ? from : 0);
        if (at < 0) continue;
        final int whole = text.squashed.indexOf(key, at) == at ? key.length : probe.length;
        final ({double top, double bottom}) rows = text.span(at, at + whole);
        starts.add((
          id: question.questionId,
          page: text.number,
          top: rows.top,
          bottom: whole == key.length ? rows.bottom : null,
        ));
        page = p;
        from = at + 1;
        break;
      }
    }
    for (int i = 0; i < starts.length; i++) {
      final ({String id, int page, double top, double? bottom}) s = starts[i];
      final ({String id, int page, double top, double? bottom})? next =
          i + 1 < starts.length && starts[i + 1].page == s.page ? starts[i + 1] : null;
      // The question's own last row; when its whole wording was not found,
      // up to the next question, or a fifth of a page.
      final double bottom = s.bottom ?? next?.top ?? math.min(1.0, s.top + 0.2);
      final double top = math.max(0, s.top - pad);
      final double end = math.min(1, bottom + pad);
      found[s.id] = PaperSnap(
        pageNumber: s.page,
        box: NormalizedBox(x: 0.04, y: top, width: 0.92, height: math.max(0.01, end - top)),
      );
    }
    return found;
  }

  /// Lower case with every space gone: the PDF's line breaks and the
  /// parser's never line up exactly.
  static String _squash(String text) => text.toLowerCase().replaceAll(RegExp(r'\s+'), '');
}

/// One page's text with each character's rectangle, in 0–1 of the page
/// from the top.
class PageTextInput {
  const PageTextInput({required this.number, required this.text, required this.rects});

  final int number;
  final String text;

  /// One per character of [text]: (top, bottom) from the top of the page.
  final List<({double top, double bottom})> rects;
}

class _PageText {
  _PageText(this.number, this.squashed, this.rows, this.asInput);

  factory _PageText.of(int number, double width, double height, PdfPageRawText? raw) {
    final String text = raw?.fullText ?? '';
    final List<({double top, double bottom})> rects = <({double top, double bottom})>[
      for (int i = 0; i < text.length; i++)
        if (raw != null && i < raw.charRects.length)
          (top: 1 - raw.charRects[i].top / height, bottom: 1 - raw.charRects[i].bottom / height)
        else
          (top: 0, bottom: 0),
    ];
    return _PageText.fromInput(PageTextInput(number: number, text: text, rects: rects));
  }

  factory _PageText.fromInput(PageTextInput input) {
    final StringBuffer squashed = StringBuffer();
    final List<({double top, double bottom})> rows = <({double top, double bottom})>[];
    for (int i = 0; i < input.text.length; i++) {
      final String c = input.text[i];
      if (c.trim().isEmpty) continue;
      squashed.write(c.toLowerCase());
      rows.add(i < input.rects.length ? input.rects[i] : (top: 0, bottom: 0));
    }
    return _PageText(input.number, squashed.toString(), rows, input);
  }

  final int number;
  final String squashed;
  final List<({double top, double bottom})> rows;
  final PageTextInput asInput;

  /// The rows characters [start] to [end] (in [squashed]) sit on.
  ({double top, double bottom}) span(int start, int end) {
    double top = 1, bottom = 0;
    for (int i = start; i < end && i < rows.length; i++) {
      final ({double top, double bottom}) r = rows[i];
      if (r.top == 0 && r.bottom == 0) continue;
      top = math.min(top, r.top);
      bottom = math.max(bottom, r.bottom);
    }
    return top > bottom ? (top: 0, bottom: 0) : (top: top, bottom: bottom);
  }
}
