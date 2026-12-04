"""Removes the examiner's red ink on a copy of the page, before any model reads it.

The original page is never changed. Only clearly bright, clearly red pen is turned white. Dark
pixels are left alone even when their hue reads as red: scanners often tint dark printed text
slightly red, and the old, looser rule (2026-12-03) wiped out the booklet's printed "Q. No.", question
numbers and "Answer:". A red pen that a scanner turned almost black can't be told apart from the
student's black pen by colour, so it stays (the readers handled such ticks well in Phase 0).
"""
import cv2
import numpy as np

# OpenCV hue runs 0–179; red wraps around 0. Saturation and brightness must both be high.
RED_LOW = ((0, 90, 110), (12, 255, 255))
RED_HIGH = ((160, 90, 110), (179, 255, 255))
RED_OVER_OTHERS = 60     # red channel must beat green and blue by this much (0–255)


def red_mask(bgr):
    hsv = cv2.cvtColor(bgr, cv2.COLOR_BGR2HSV)
    mask = cv2.inRange(hsv, np.array(RED_LOW[0]), np.array(RED_LOW[1]))
    mask |= cv2.inRange(hsv, np.array(RED_HIGH[0]), np.array(RED_HIGH[1]))
    b, g, r = (bgr[..., i].astype(np.int16) for i in range(3))
    mask[(r - np.maximum(g, b)) < RED_OVER_OTHERS] = 0
    return cv2.dilate(mask, np.ones((3, 3), np.uint8), iterations=1)


def remove_red(bgr):
    """(cleaned copy, share of the page that was red ink)."""
    mask = red_mask(bgr)
    out = bgr.copy()
    out[mask > 0] = (255, 255, 255)
    return out, float((mask > 0).mean())
