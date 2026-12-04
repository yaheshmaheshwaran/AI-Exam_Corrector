# Ground truth for the OCR spike

The correct text of the three test pages (`spike-2026-12-03/spike/page_00N.jpg`), written word for
word, **with the student's own spelling**. Words the student crossed out are in `~~ ~~`.

Excluded on purpose:
- the examiner's ticks and marks,
- the printed "Page No." footer,
- the "Learn Beyond" watermark,
- the edge of the facing page.

Line breaks don't matter: the scorer collapses all spacing.

`checks.json` lists the words that matter most:
- the student's misspellings, which must survive;
- words the student crossed out;
- question labels.

Readings still to confirm on the paper are listed under `confirm`.

## Pages 4–14 (drafted 2026-12-04, waiting for the user's check)

`page_004.txt` … `page_014.txt` are my drafts, read from the page images (`../scan-2026-12-04/pages/`)
with Nanonets' reading as the starting point. Same rules as above, plus:
- drawings (flowcharts, block diagrams) are left out of the text; their heading (e.g. `WORKFLOW:`) stays;
- the examiner's numbers in the margin (scores) are left out.

Until the user confirms them, they are drafts: don't add them to `checks.json` or report scores on them.
