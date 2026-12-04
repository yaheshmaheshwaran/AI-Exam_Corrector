"""Spots a reader that got stuck repeating itself, or stopped at its length limit."""
import re
from collections import Counter

MARKUP = re.compile(r"<[^>]*>")


def looks_stuck(text, finish_reason=None):
    if finish_reason == "length":
        return True
    # Only the words count: markup (<tr>, </td>) and short cells ("[ b ]" in an MCQ grid) repeat in
    # every table. A real loop that only repeats short bits runs to the length limit (caught above).
    lines = [w for w in (MARKUP.sub("", l).strip() for l in text.splitlines()) if len(w) >= 12]
    run = 1
    for prev, cur in zip(lines, lines[1:]):
        run = run + 1 if cur == prev else 1
        if run >= 4:
            return True
    if lines and Counter(lines).most_common(1)[0][1] >= 8:
        return True
    return bool(re.search(r"(.{20,}?)\1{4,}", text, re.S))
