"""Flags words where the main reader may have corrected the student's spelling.

Nanonets sometimes "fixes" a misspelling (the student wrote "Defenition", it returns
"Definition"). TrOCR reads each row letter by letter and keeps more misspellings, but it is
rough overall. Where the two disagree by a letter or two on the same word, the word is flagged
"possible misspelling". The text itself is never changed; the teacher checks the page image.
"""
import re
from difflib import SequenceMatcher

WORD = re.compile(r"[A-Za-z]+")


def _distance(a, b):
    prev = list(range(len(b) + 1))
    for i, ca in enumerate(a, 1):
        cur = [i]
        for j, cb in enumerate(b, 1):
            cur.append(min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (ca != cb)))
        prev = cur
    return prev[-1]


def close_but_different(main, check):
    a, b = main.lower(), check.lower()
    if a == b or len(a) < 4:
        return False
    d = _distance(a, b)
    return 1 <= d <= 2 and d <= 0.34 * len(a)


def flags(text, check_text):
    """[(start, end, word)] in `text` that `check_text` spells slightly differently."""
    main = [(m.start(), m.end(), m.group()) for m in WORD.finditer(text)]
    other = [m.group() for m in WORD.finditer(check_text)]
    out = []
    matcher = SequenceMatcher(None, [w.lower() for _, _, w in main], [w.lower() for w in other], autojunk=False)
    for op, i1, i2, j1, j2 in matcher.get_opcodes():
        if op != "replace" or (i2 - i1) != (j2 - j1):
            continue
        for (s, e, word), seen in zip(main[i1:i2], other[j1:j2]):
            if close_but_different(word, seen):
                out.append((s, e, word))
    return out
