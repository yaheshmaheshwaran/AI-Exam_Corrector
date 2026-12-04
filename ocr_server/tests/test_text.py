"""Reader text handling: Markdown split, alignment to rows, spelling flags, loop detection."""
from pipeline import align, loops, markdown, rows, spelling


def test_struck_words_kept_and_located():
    item = markdown.parse("It has ~~no~~ low-memory.").items[0]
    assert item.text == "It has no low-memory."
    s, e = item.struck[0]
    assert item.text[s:e] == "no"


def test_table_rows_mermaid_footer_and_tags():
    md = ("PART - A\n<table><tr><td>Q. No. 1.</td><td>[ b ]</td><td>Answer: A dedicated application.</td></tr>"
          "<tr><td>2.</td><td>[ b ]</td><td>Answer: Data processing</td></tr></table>\n"
          "<mermaid>\ngraph TD\n A --> B\n</mermaid>\n<watermark>Learn Beyond</watermark>\n"
          "```c\nvoid setup()\n```\nPage No. 4\n<page_number>5</page_number>")
    parsed = markdown.parse(md)
    kinds = [(i.kind, i.text) for i in parsed.items]
    assert kinds[0] == ("text", "PART - A")
    assert kinds[1] == ("table_row", "Q. No. 1. | [ b ] | Answer: A dedicated application.")
    assert kinds[2][0] == "table_row"
    assert ("code", "void setup()") in kinds
    assert [k for k, _ in kinds].count("footer") == 2
    assert parsed.diagrams[0]["kind"] == "mermaid" and "A --> B" in parsed.diagrams[0]["text"]
    assert parsed.watermarks == ["Learn Beyond"]


def test_heading_and_bold_markup_removed():
    items = markdown.parse("## **CONSTRANTS:**").items
    assert items[0].text == "CONSTRANTS:"      # the student's spelling survives


def test_margin_label_joins_its_row_and_edge_sliver_stays_apart():
    boxes = [[339, 499, 751, 556], [189, 502, 300, 546], [0, 520, 60, 560]]
    out = rows.group(boxes, 1653, 2339, ["Embedded Systems :", "21-6 )", "the"])
    real = [r for r in out if not r.edge]
    assert len(real) == 1 and real[0].text == "21-6 ) Embedded Systems :"
    assert any(r.edge for r in out)


def test_alignment_paragraph_over_rows_and_unmatched_row():
    items = ["21. b) Embedded Systems:", "An embedded system is a system which has embedded software and hardware",
             "Page No. 2"]
    row_texts = ["21-6 ) . Embedded Systems :", "An embedded system is a system which has",
                 "embedded software and hardwae", "stray scribble xq", "Page No. 2 ."]
    m = align.align(items, row_texts)
    assert m[0].rows == [0]
    assert m[1].rows == [1, 2]
    assert m[2].rows == [4]


def test_spelling_flags_close_differences_only():
    assert [w for _, _, w in spelling.flags("Definition:", "Defenition :")] == ["Definition"]
    assert spelling.flags("An embedded system", "An embedded system") == []
    assert spelling.flags("the cat", "teh cot") == []          # short words are not flagged
    assert spelling.flags("Microprocessor", "banana") == []     # too different: a misreading, not spelling


def test_loops():
    assert loops.looks_stuck("a\n" + "the same line here\n" * 5)
    assert loops.looks_stuck("fine", finish_reason="length")
    assert not loops.looks_stuck("one line\nanother line\nthird line")


def test_table_markup_is_not_a_loop():
    rows = "".join(f"<tr>\n<td>{n}.</td>\n<td>[ b ]</td>\n<td>Answer: item {n}</td>\n</tr>\n" for n in range(1, 11))
    assert not loops.looks_stuck("<table>\n" + rows + "</table>")
    assert loops.looks_stuck("<td>same words here</td>\n" * 9)


def test_flowchart_words_found_among_missed_rows():
    from pipeline import combine
    text = "Workflow:\n<mermaid>\ngraph TD\n A[Sensors] --> B[Processor]\n B --> C[Actuator]\n</mermaid>\n"
    boxes = [[100, 100, 600, 140], [300, 300, 420, 340], [300, 400, 440, 440], [300, 500, 430, 540]]
    trocr = ["Workflow :", "sencars", "Procesor", "Activator ."]
    drawing = [{"block_label": "image", "block_bbox": [0, 900, 150, 1000]}]      # an examiner's slash
    result = combine.build(1000, 1400, {"model": "nanonets", "text": text}, boxes, trocr, drawing)
    assert result["missed_rows"] == []
    d = result["diagrams"][0]
    assert d["region_id"] is None and d["box"][1] < 0.25 and len(d["check_words"]) == 3


def test_signature_is_its_own_kind_never_answer_text():
    parsed = markdown.parse("10. Answer: HC-SR04 ultrasonic.\n\n<signature>A</signature>\n")
    kinds = [(it.kind, it.text) for it in parsed.items]
    assert ("signature", "A") in kinds and ("text", "A") not in kinds
