"""Groups PP-OCRv5 line boxes into rows of writing, and spots the facing page at the edge.

PP-OCRv5 often cuts one written line into several boxes: the margin label "21. b)" and the words
after it, or words with a wide gap. Boxes that share most of their height are one row.
"""
from dataclasses import dataclass, field


@dataclass
class Row:
    box: list                       # [x1, y1, x2, y2] in pixels
    members: list = field(default_factory=list)   # indexes into the PP-OCRv5 boxes, left to right
    text: str = ""                  # TrOCR's reading of the members, joined
    edge: bool = False              # facing page or a sliver at the page edge

    @property
    def height(self):
        return self.box[3] - self.box[1]


def _overlap(a, b):
    return max(0, min(a[3], b[3]) - max(a[1], b[1]))


def group(boxes, width, height, texts=None):
    """Rows top to bottom. `texts` are TrOCR's readings of `boxes`, same order."""
    order = sorted(range(len(boxes)), key=lambda i: (boxes[i][1] + boxes[i][3]) / 2)
    rows = []
    for i in order:
        b = boxes[i]
        h = max(1, b[3] - b[1])
        best, best_share = None, 0.0
        if is_edge(b, width):      # a sliver of the facing page never joins a real row
            rows.append(Row(list(b), [i]))
            continue
        for row in rows[-4:]:      # only the last few rows can share this height
            if is_edge(row.box, width):
                continue
            share = _overlap(b, row.box) / max(1, min(h, row.height))
            clash = any(_overlap_x(b, boxes[m]) > 0.5 * min(_w(b), _w(boxes[m])) for m in row.members)
            if share >= 0.5 and not clash and share > best_share:
                best, best_share = row, share
        if best is None:
            rows.append(Row(list(b), [i]))
        else:
            best.members.append(i)
            best.box = [min(best.box[0], b[0]), min(best.box[1], b[1]), max(best.box[2], b[2]), max(best.box[3], b[3])]
    for row in rows:
        row.members.sort(key=lambda m: boxes[m][0])
        if texts is not None:
            row.text = " ".join(texts[m].strip() for m in row.members if texts[m].strip())
        row.edge = is_edge(row.box, width)
    rows.sort(key=lambda r: (r.box[1] + r.box[3]) / 2)
    return rows


def _w(b):
    return max(1, b[2] - b[0])


def _overlap_x(a, b):
    return max(0, min(a[2], b[2]) - max(a[0], b[0]))


def is_edge(box, width):
    """A narrow row touching the left or right edge: the facing page of an open booklet, or a sliver
    of it. Real writing starts inside the page, so these are kept out of the text."""
    x1, _, x2, _ = box
    narrow = (x2 - x1) < 0.2 * width
    return narrow and (x1 <= 0.012 * width or x2 >= 0.988 * width)
