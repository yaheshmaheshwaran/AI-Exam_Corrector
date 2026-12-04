"""Builds one page's result ("scan:v1") from the readers' outputs.

- Text: the main reader (Nanonets, or GLM-OCR as backup), line by line, never edited.
- Position: each line placed on the PP-OCRv5 rows it covers (align.py).
- Blocks: PaddleOCR-VL's layout (text, formula with LaTeX, table, drawing, header/footer).
- Flags: words TrOCR spells slightly differently ("possible misspelling"), strokes through the
  middle of a row ("may be crossed out"), words the reader marked ~~struck~~.
- Writing the reader left out (rows nobody matched) is returned with TrOCR's reading, so no
  writing is lost silently.
"""
import re

import config
from pipeline import align, markdown, rows as rowsmod, spelling, strike

FORMULA = {"formula", "display_formula", "inline_formula", "formula_number"}
TABLE = {"table"}
DRAWING = {"image", "chart", "figure", "seal"}
PRINTED = {"header", "footer", "number", "header_image", "footer_image", "aside_text"}
SPELL_MIN_MATCH = 0.6     # only compare spellings where the rows clearly are this line


def _norm_box(box, w, h):
    x1, y1, x2, y2 = box
    return [round(x1 / w, 4), round(y1 / h, 4), round(x2 / w, 4), round(y2 / h, 4)]


def _union(boxes):
    return [min(b[0] for b in boxes), min(b[1] for b in boxes), max(b[2] for b in boxes), max(b[3] for b in boxes)]


def _merge(spans):
    out = []
    for s, e in sorted(spans):
        if out and s <= out[-1][1]:
            out[-1] = (out[-1][0], max(out[-1][1], e))
        else:
            out.append((s, e))
    return out


def _region_type(label):
    label = (label or "").lower()
    if label in FORMULA:
        return "formula"
    if label in TABLE:
        return "table"
    if label in DRAWING:
        return "drawing"
    if label in PRINTED:
        return "printed"
    if "title" in label:
        return "heading"
    return "text"


def _regions(blocks, w, h):
    out = []
    for k, b in enumerate(sorted(blocks, key=lambda b: b.get("block_order") or 0)):
        kind = _region_type(b.get("block_label"))
        region = {"id": f"r{k + 1}", "type": kind, "label": b.get("block_label"),
                  "box": _norm_box(b["block_bbox"], w, h), "px": b["block_bbox"], "order": k + 1}
        content = (b.get("block_content") or "").strip()
        if kind == "formula" and content:
            region["latex"] = content.strip("$ \n")
        if kind == "table" and content:
            region["html"] = content
        out.append(region)
    return out


def _region_of(box, regions):
    cx, cy = (box[0] + box[2]) / 2, (box[1] + box[3]) / 2
    for r in regions:
        x1, y1, x2, y2 = r["px"]
        if x1 - 8 <= cx <= x2 + 8 and y1 - 8 <= cy <= y2 + 8:
            return r["id"]
    best, gap = None, None          # a margin label sits beside its block, not inside it
    for r in regions:
        x1, y1, x2, y2 = r["px"]
        if min(box[3], y2) - max(box[1], y1) > 0:
            d = max(0, x1 - box[2], box[0] - x2)
            if gap is None or d < gap:
                best, gap = r["id"], d
    return best


DIAGRAM_KEYWORDS = {"graph", "flowchart", "subgraph", "end", "style", "class", "classdef", "click"}
DIAGRAM_MIN_ROWS = 2      # one matching word could be chance; two rows place the diagram
DIAGRAM_WORD_SIM = 0.7    # TrOCR spells hand-drawn labels roughly ("sencars" for "sensors")


def _words(text):
    return [w.lower() for w in re.findall(r"[A-Za-z]{3,}", text)]


def _diagram_rows(diagram_text, missed):
    """Missed rows whose words are the diagram's own words (TrOCR's rough reading)."""
    own = {w for w in _words(diagram_text) if w not in DIAGRAM_KEYWORDS and not re.fullmatch(r"[a-z]?\d*", w)}
    if not own:
        return []
    return [m for m in missed
            if any(align.similarity(w, o) >= DIAGRAM_WORD_SIM for w in _words(m["check_text"]) for o in own)]


def _overlaps(a, b):
    return min(a[2], b[2]) > max(a[0], b[0]) and min(a[3], b[3]) > max(a[1], b[1])


def build(width, height, reader, boxes, check_texts, layout_blocks, ink_mask=None, timings=None):
    """reader = {"model", "text", "finish_reason", "backup_used"}; boxes are PP-OCRv5 pixel boxes,
    check_texts TrOCR's reading of each box; ink_mask from strike.ink_without_rules (optional)."""
    parsed = markdown.parse(reader.get("text") or "")
    rows = rowsmod.group(boxes, width, height, check_texts)
    live = [r for r in rows if not r.edge]
    regions = _regions(layout_blocks or [], width, height)
    matches = align.align([it.text for it in parsed.items], [r.text for r in live])
    drawing_regions = {r["id"] for r in regions if r["type"] == "drawing"}

    lines, used = [], set()
    for order, (item, m) in enumerate(zip(parsed.items, matches), start=1):
        used.update(m.rows)
        row_boxes = [live[j].box for j in m.rows]
        box = _union(row_boxes) if row_boxes else None
        region_id = _region_of(box, regions) if box else None
        line = {"id": f"l{order}", "order": order, "kind": item.kind, "text": item.text,
                "box": _norm_box(box, width, height) if box else None,
                "rows": [_norm_box(b, width, height) for b in row_boxes],
                "match": round(m.score, 3), "region_id": region_id, "indent": None,
                "struck_by_reader": [{"start": s, "end": e} for s, e in item.struck],
                "may_be_crossed_out": [], "possible_misspellings": []}
        if m.rows and m.score >= SPELL_MIN_MATCH and item.kind in ("text", "heading", "table_row"):
            check = " ".join(live[j].text for j in m.rows)
            line["possible_misspellings"] = [{"start": s, "end": e} for s, e, _ in spelling.flags(item.text, check)]
        if ink_mask is not None and region_id not in drawing_regions:
            for b in row_boxes:
                for x1, x2 in _merge(strike.struck_spans(ink_mask[b[1]:b[3], b[0]:b[2]])):
                    line["may_be_crossed_out"].append(_norm_box([b[0] + x1, b[1], b[0] + x2, b[3]], width, height))
        lines.append(line)

    placed = [l for l in lines if l["box"] and l["kind"] != "footer"]
    if placed:
        lefts = sorted(l["box"][0] for l in placed)
        margin = lefts[len(lefts) // 10]
        for l in placed:
            l["indent"] = round(l["box"][0] - margin, 4)

    # Rows nobody matched: words inside a drawing belong to the drawing; anything else is writing
    # the reader left out.
    missed, inside = [], {}
    for j, r in enumerate(live):
        if j in used or not r.text.strip():
            continue
        region_id = _region_of(r.box, regions)
        if region_id in drawing_regions:
            inside.setdefault(region_id, []).append(r.text)
        else:
            missed.append({"box": _norm_box(r.box, width, height), "check_text": r.text})
    diagrams = []
    drawing_list = [r for r in regions if r["type"] == "drawing"]
    for k, d in enumerate(parsed.diagrams):
        region = drawing_list[k] if k < len(drawing_list) else None
        diagram = {"kind": d["kind"], "text": d["text"], "region_id": region["id"] if region else None,
                   "box": region["box"] if region else None,
                   "check_words": inside.get(region["id"], []) if region else []}
        # PaddleOCR-VL sometimes calls a hand-drawn flowchart "text" (and an examiner's slash a
        # "drawing"). Then the flowchart's words end up as missed rows: find them by the diagram's
        # own words and take the diagram's place from them.
        own = _diagram_rows(d["text"], missed)
        if len(own) >= DIAGRAM_MIN_ROWS:
            box = _union([m["box"] for m in own])
            if not (region and _overlaps(region["box"], box)):
                diagram.update(region_id=None, box=[round(v, 4) for v in box], check_words=[])
            diagram["check_words"] = diagram["check_words"] + [m["check_text"] for m in own]
            missed = [m for m in missed if m not in own]
        diagrams.append(diagram)

    warnings = []
    if reader.get("backup_used"):
        warnings.append(f"main reader failed ({reader.get('main_problem')}); page read by the backup ({reader.get('model')})")
    if missed:
        warnings.append(f"{len(missed)} row(s) of writing are not in the reader's text; see missed_rows")
    unplaced = sum(1 for l in lines if not l["box"] and l["kind"] != "footer")
    if unplaced:
        warnings.append(f"{unplaced} line(s) could not be placed on the page")
    for r in regions:
        r.pop("px", None)
    return {
        "schema": config.SCHEMA, "server_version": config.SERVER_VERSION,
        "page": {"width": width, "height": height},
        "models": {"text": reader.get("model"), "layout": config.PADDLE_VL_NAME,
                   "lines": config.LINE_DETECTOR, "spelling_check": config.TROCR},
        "blank": not any(l["kind"] != "footer" for l in lines) and not missed,
        "markdown": reader.get("text") or "",
        "lines": lines, "regions": regions, "diagrams": diagrams, "missed_rows": missed,
        "edge_rows": [_norm_box(r.box, width, height) for r in rows if r.edge],
        "watermarks": parsed.watermarks, "warnings": warnings, "timings": timings or {},
    }
