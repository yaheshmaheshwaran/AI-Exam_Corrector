"""Image steps on synthetic pages: red-ink removal and the crossed-out check."""
import cv2
import numpy as np

from pipeline import ink, strike


def test_red_ink_removed_blue_and_black_kept():
    page = np.full((200, 300, 3), 255, np.uint8)
    cv2.line(page, (10, 50), (290, 50), (180, 40, 20), 3)     # blue pen (BGR)
    cv2.line(page, (10, 100), (290, 100), (20, 20, 20), 3)    # black pen
    cv2.line(page, (10, 150), (290, 150), (30, 30, 200), 3)   # red examiner pen
    clean, share = ink.remove_red(page)
    assert share > 0
    assert clean[150, 150].tolist() == [255, 255, 255]
    assert clean[50, 150].tolist() != [255, 255, 255]
    assert clean[100, 150].tolist() != [255, 255, 255]
    assert page[150, 150].tolist() != [255, 255, 255]           # the original is untouched


def test_dark_print_with_a_red_tint_is_kept():
    page = np.full((100, 300, 3), 255, np.uint8)
    cv2.line(page, (10, 50), (290, 50), (45, 40, 75), 3)      # dark printed text, scanner's red cast
    clean, share = ink.remove_red(page)
    assert share == 0 and clean[50, 150].tolist() == [45, 40, 75]


def test_real_scan_keeps_printed_question_numbers():
    import os
    path = os.path.join(os.path.dirname(__file__), "..", "eval", "scan-2026-12-04", "pages", "page-01.jpg")
    if not os.path.exists(path):
        import pytest
        pytest.skip("real script pages not present")
    _, share = ink.remove_red(cv2.imread(path))
    assert share < 0.001                     # the old rule removed the printed "Q. No.", "2.", "Answer:"


def _word_row(width=400, height=60):
    row = np.zeros((height, width), np.uint8)
    for x in range(10, width - 20, 9):                         # letter-like strokes, close together
        cv2.line(row, (x, 12), (x + 6, 48), 255, 3)
    return row


def test_stroke_through_the_middle_is_flagged():
    row = _word_row()
    cv2.line(row, (40, 30), (300, 30), 255, 3)
    spans = strike.struck_spans(row)
    assert spans and spans[0][0] <= 45 and spans[0][1] >= 290


def test_underline_and_plain_words_are_not_flagged():
    row = _word_row()
    assert strike.struck_spans(row) == []
    cv2.line(row, (10, 57), (380, 57), 255, 3)                 # underline at the bottom
    assert strike.struck_spans(row) == []


def test_ruled_lines_removed_from_ink_mask():
    gray = np.full((300, 1600), 255, np.uint8)
    cv2.line(gray, (0, 100), (1599, 100), 90, 2)               # printed ruled line across the page
    cv2.putText(gray, "word", (200, 200), cv2.FONT_HERSHEY_SIMPLEX, 2, 0, 4)
    mask = strike.ink_without_rules(gray)
    assert mask[100, 800] == 0
    assert mask[180:205, 200:330].any()
