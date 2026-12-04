"""Splits a reader's Markdown (Nanonets / GLM-OCR) into the page's lines, in reading order.

Each item is one line of writing the way the reader returned it: a paragraph, a heading, one table
row, one code line or the printed footer. Diagrams (<mermaid>, <img>) are kept apart, because they
are drawings, not lines. Struck-through words (~~ ~~) stay in the text; only the markup is removed,
and their positions are returned so the app can show them. Nothing the student wrote is dropped.
"""
import html
import re
from dataclasses import dataclass, field

FOOTER = re.compile(r"^\s*page\s*no\.?\s*[:\-]?\s*\d*\s*\.?\s*$", re.I)
TAG_BLOCK = re.compile(r"<(mermaid|img|signature|watermark|page_number)>(.*?)</\1>", re.S | re.I)
TABLE = re.compile(r"<table.*?</table>", re.S | re.I)
ROW = re.compile(r"<tr.*?>(.*?)</tr>", re.S | re.I)
CELL = re.compile(r"<t[hd].*?>(.*?)</t[hd]>", re.S | re.I)
STRUCK = re.compile(r"~~(.*?)~~")


@dataclass
class Item:
    kind: str                       # text | heading | table_row | code | footer
    text: str                       # markup removed, every written character kept
    struck: list = field(default_factory=list)   # [(start, end)] spans the reader marked as crossed out


@dataclass
class Parsed:
    items: list
    diagrams: list                  # {"kind": "mermaid" | "image", "text": ...}
    watermarks: list


def _unstrike(text):
    """Removes ~~ markup, keeping the words and where they were."""
    out, spans, pos = [], [], 0
    for m in STRUCK.finditer(text):
        out.append(text[pos:m.start()])
        start = sum(len(p) for p in out)
        out.append(m.group(1))
        spans.append((start, start + len(m.group(1))))
        pos = m.end()
    out.append(text[pos:])
    return "".join(out), spans


def _clean(text):
    text = re.sub(r"<br\s*/?>", " ", text, flags=re.I)
    text = re.sub(r"<[^>]+>", " ", text)
    text = html.unescape(text)
    return re.sub(r"[ \t]+", " ", text).strip()


def _item(kind, raw):
    text, struck = _unstrike(raw)
    if kind in ("text", "heading"):
        text = re.sub(r"^\s*#{1,6}\s*", "", text)
        text = re.sub(r"\*\*(.+?)\*\*", r"\1", text)
    text = _clean(text) if kind != "code" else text.rstrip()
    if not text.strip():
        return None
    if FOOTER.match(text):
        kind = "footer"
    # Positions shift when markup is removed; find the struck words again in the cleaned text.
    spans, cursor = [], 0
    raw_plain, _ = _unstrike(raw)
    for s, e in struck:
        word = raw_plain[s:e].strip()
        if not word:
            continue
        at = text.find(word, cursor)
        if at < 0:
            at = text.find(word)
        if at >= 0:
            spans.append((at, at + len(word)))
            cursor = at + len(word)
    return Item(kind, text, spans)


def parse(markdown):
    diagrams, watermarks, keep = [], [], {}

    def hold(m):
        tag, body = m.group(1).lower(), m.group(2).strip()
        if tag == "mermaid":
            diagrams.append({"kind": "mermaid", "text": body})
            return "\n"
        if tag == "img":
            diagrams.append({"kind": "image", "text": _clean(body)})
            return "\n"
        if tag == "watermark":
            watermarks.append(_clean(body))
            return "\n"
        if tag == "page_number":
            key = f"\x00{len(keep)}\x00"
            keep[key] = ("footer", f"Page No. {_clean(body)}")
            return f"\n{key}\n"
        # A signature or initials: kept, as its own kind. On an answer page it is
        # most often the examiner's mark, which must never become answer text.
        key = f"\x00{len(keep)}\x00"
        keep[key] = ("signature", _clean(body))
        return f"\n{key}\n"

    text = TAG_BLOCK.sub(hold, markdown.replace("\r\n", "\n"))

    def table(m):
        key = f"\x00{len(keep)}\x00"
        keep[key] = ("table", m.group(0))
        return f"\n{key}\n"

    text = TABLE.sub(table, text)
    items, in_code = [], False
    for line in text.split("\n"):
        stripped = line.strip()
        if stripped.startswith("```"):
            in_code = not in_code
            continue
        if stripped in keep:
            kind, body = keep[stripped]
            if kind == "table":
                for row in ROW.findall(body):
                    cells = [c for c in (_clean(cell) for cell in CELL.findall(row)) if c]
                    item = _item("table_row", " | ".join(cells)) if cells else None
                    if item:
                        items.append(item)
            else:
                item = _item(kind, body)
                if item:
                    items.append(item)
            continue
        if not stripped:
            continue
        kind = "code" if in_code else ("heading" if stripped.startswith("#") else "text")
        item = _item(kind, line)
        if item:
            items.append(item)
    return Parsed(items, diagrams, watermarks)
