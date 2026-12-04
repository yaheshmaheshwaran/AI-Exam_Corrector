"""The page builder on the real IoT script read on Kaggle (Phase 0b outputs). Skipped when the
eval folder is not on this machine (it holds a real student's script and is not committed)."""
import glob
import json
import os

import cv2
import pytest

from pipeline import combine, ink, strike

DATA = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                    "eval", "together-2026-12-03", "together")
pytestmark = pytest.mark.skipif(not os.path.isdir(DATA), reason="Phase 0b outputs not present")


def page(p):
    img = cv2.imread(f"{DATA}/page_{p}.jpg")
    clean, _ = ink.remove_red(img)
    mask = strike.ink_without_rules(cv2.cvtColor(clean, cv2.COLOR_BGR2GRAY))
    blocks = json.load(open(glob.glob(f"{DATA}/layout_page_{p}/*.json")[0])).get("parsing_res_list", [])
    return combine.build(img.shape[1], img.shape[0], {"model": "nanonets", "text": open(f"{DATA}/nanonets_page_{p}.md").read()},
                         json.load(open(f"{DATA}/page_{p}_lines.json")),
                         open(f"{DATA}/trocr_page_{p}.txt").read().split("\n"), blocks, mask)


def flagged(result):
    return [l["text"][f["start"]:f["end"]] for l in result["lines"] for f in l["possible_misspellings"]]


def test_margin_label_is_placed_at_the_margin():
    result = page("002")
    label = next(l for l in result["lines"] if l["text"].startswith("21. b)"))
    assert label["box"] and label["box"][0] < 0.13          # starts left of the margin rule
    assert label["indent"] <= 0
    assert all(l["box"] for l in result["lines"])
    assert result["missed_rows"] == []


def test_corrected_spellings_are_flagged():
    # The student wrote Arudino, Defenition, curtain, exceded; Nanonets "corrected" each one.
    assert "Arduino" in flagged(page("001"))
    assert "Definition" in flagged(page("002"))
    assert {"certain", "exceeded"} <= set(flagged(page("003")))


def test_crossed_out_words_flagged_never_removed():
    result = page("004")
    line = next(l for l in result["lines"] if "provides the" in l["text"])
    assert line["may_be_crossed_out"]
    assert "provides" in line["text"]


def test_diagram_kept_with_its_drawing_block():
    result = page("004")
    assert result["diagrams"] and result["diagrams"][0]["kind"] == "mermaid"
    assert result["diagrams"][0]["region_id"]


def test_facing_page_slivers_are_kept_out():
    result = page("006")
    assert result["edge_rows"]
    assert result["lines"][0]["text"].startswith("22. a)")
