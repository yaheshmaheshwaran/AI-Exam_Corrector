"""Looks for a pen stroke drawn through the middle of a row of writing: possibly crossed out.

Flag only. Crossed-out writing is never removed, because the check can be wrong (a long dash,
a fraction bar, an examiner's line that was not red). The booklet's ruled lines run across the
whole page, so they are found first and taken out; underlines sit at the bottom of the row, so
only the middle band counts.
"""
import cv2
import numpy as np


def ink_without_rules(gray):
    """Binary ink mask (255 = ink) of the whole page, with the long printed ruled lines removed."""
    ink = cv2.adaptiveThreshold(gray, 255, cv2.ADAPTIVE_THRESH_MEAN_C, cv2.THRESH_BINARY_INV, 31, 15)
    width = gray.shape[1]
    rules = cv2.morphologyEx(ink, cv2.MORPH_OPEN, cv2.getStructuringElement(cv2.MORPH_RECT, (max(50, width // 5), 1)))
    rules = cv2.dilate(rules, np.ones((5, 1), np.uint8))
    return cv2.bitwise_and(ink, cv2.bitwise_not(rules))


def struck_spans(ink_row):
    """[(x1, x2)] of long horizontal strokes through the middle of a row's ink mask."""
    h, w = ink_row.shape[:2]
    if h < 12 or w < 30:
        return []
    length = max(25, int(1.6 * h))
    horizontal = cv2.morphologyEx(ink_row, cv2.MORPH_OPEN, cv2.getStructuringElement(cv2.MORPH_RECT, (length, 1)))
    band = np.zeros_like(horizontal)
    top, bottom = int(0.3 * h), int(0.72 * h)
    band[top:bottom] = horizontal[top:bottom]
    count, _, stats, _ = cv2.connectedComponentsWithStats(band)
    spans = []
    for x, y, bw, bh, _ in stats[1:count]:
        if bw < length or bh > 0.35 * h:
            continue
        # A stroke through words has letters above AND below it along most of its length. A tilted
        # ruled line of a phone photo has letters only above it (it runs along the baseline).
        reach = max(4, int(0.22 * h))
        above = ink_row[max(0, y - reach):max(0, y - 2), x:x + bw]
        below = ink_row[min(h, y + bh + 2):min(h, y + bh + reach), x:x + bw]
        if above.size == 0 or below.size == 0:
            continue
        crossing = (_near(above) & _near(below)).mean()
        if crossing >= 0.5:
            spans.append((int(x), int(x + bw)))
    return spans


def _near(part, reach=5):
    """Columns with ink, widened by a few pixels: a letter's strokes above and below a line
    are rarely in exactly the same column."""
    cols = (part > 0).any(axis=0).astype(np.uint8)
    return np.convolve(cols, np.ones(2 * reach + 1, np.uint8), mode="same") > 0
