"""Gives each line the reader returned a place on the page.

Nanonets returns the page text without positions, and often joins a wrapped paragraph into one
line. PP-OCRv5 gives positions without reliable text, and TrOCR's reading of each row is rough
(about 80% of characters right) but good enough to recognise. A monotone alignment matches each
reader line to a run of rows (1–6), or to two reader lines sharing one row, in reading order.
"""
import re
from dataclasses import dataclass

try:
    from rapidfuzz.fuzz import ratio as _ratio

    def similarity(a, b):
        return _ratio(a, b) / 100.0
except ImportError:                     # slower, same idea
    from difflib import SequenceMatcher

    def similarity(a, b):
        return SequenceMatcher(None, a, b).ratio()

MAX_ROWS = 6          # a paragraph rarely wraps over more rows than this
MIN_SIM = 0.35        # below this a pairing costs more than leaving both unmatched


def norm(text):
    return re.sub(r"\s+", " ", re.sub(r"[^a-z0-9 ]", " ", text.lower())).strip()


@dataclass
class Match:
    item: int          # index of the reader line
    rows: list         # indexes of the rows it covers (may be empty: no place found)
    score: float       # similarity of the texts, 0–1


def align(item_texts, row_texts):
    """Returns one Match per reader line, in order. Rows nobody matched are left out."""
    a = [norm(t) for t in item_texts]
    b = [norm(t) for t in row_texts]
    n, m = len(a), len(b)
    neg = float("-inf")
    best = [[neg] * (m + 1) for _ in range(n + 1)]
    back = [[None] * (m + 1) for _ in range(n + 1)]
    best[0][0] = 0.0
    joined = {}

    def rows_text(j, k):
        key = (j, k)
        if key not in joined:
            joined[key] = " ".join(x for x in b[j:j + k] if x)
        return joined[key]

    for i in range(n + 1):
        for j in range(m + 1):
            here = best[i][j]
            if here == neg:
                continue
            if j < m and here > best[i][j + 1]:                 # row with no reader line
                best[i][j + 1], back[i][j + 1] = here, ("row", i, j)
            if i < n and here > best[i + 1][j]:                 # reader line with no row
                best[i + 1][j], back[i + 1][j] = here, ("item", i, j)
            if i < n and a[i]:
                for k in range(1, min(MAX_ROWS, m - j) + 1):    # one reader line over k rows
                    target = rows_text(j, k)
                    sim = similarity(a[i], target)
                    gain = (sim - MIN_SIM) * (len(a[i]) + len(target)) / 2
                    if here + gain > best[i + 1][j + k]:
                        best[i + 1][j + k], back[i + 1][j + k] = here + gain, ("match", i, j, k, sim)
            if i + 1 < n and j < m and a[i] and a[i + 1]:       # two reader lines in one row
                both = a[i] + " " + a[i + 1]
                sim = similarity(both, b[j])
                gain = (sim - MIN_SIM) * (len(both) + len(b[j])) / 2
                if here + gain > best[i + 2][j + 1]:
                    best[i + 2][j + 1], back[i + 2][j + 1] = here + gain, ("pair", i, j, sim)

    matches = {}
    i, j = n, m
    while (i, j) != (0, 0):
        step = back[i][j]
        if step[0] == "row":
            i, j = step[1], step[2]
        elif step[0] == "item":
            matches[step[1]] = Match(step[1], [], 0.0)
            i, j = step[1], step[2]
        elif step[0] == "match":
            _, si, sj, k, sim = step
            matches[si] = Match(si, list(range(sj, sj + k)), sim)
            i, j = si, sj
        else:
            _, si, sj, sim = step
            matches[si] = Match(si, [sj], sim)
            matches[si + 1] = Match(si + 1, [sj], sim)
            i, j = si, sj
    return [matches[k] for k in range(n)]
