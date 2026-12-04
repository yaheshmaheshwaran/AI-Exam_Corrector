"""Scores OCR outputs against the hand-checked ground truth.

Usage:  python3 score.py <spike results folder> [<ground truth folder>]

For every reader and page it reports:
  char_acc   1 − character edit distance ÷ ground-truth length (order matters, case matters)
  word_rec   share of the ground truth's words the reader produced (order ignored)
  word_prec  share of the reader's words that are in the ground truth (order ignored)
  spelling   the student's own misspellings kept as written (checks.json)
  struck     crossed-out words: whether the reader marked a strike (~~ ~~), and which word
  labels     question labels found (they decide which answer belongs to which question)
"""
import json
import re
import sys
from collections import Counter
from pathlib import Path

PAGES = ["001", "002", "003"]

READERS = {
    "TrOCR Large (+PP-OCRv5 lines)": lambda d, p: _trocr(d / f"trocr_page_{p}.txt"),
    "PaddleOCR-VL 1.6 native": lambda d, p: _read(d / "paddle_vl" / f"page_{p}" / f"page_{p}.md"),
    "PaddleOCR-VL 1.6 vLLM": lambda d, p: _read(d / "paddle_vl_vllm" / f"page_{p}" / f"page_{p}.md"),
    "GLM-OCR": lambda d, p: _read(d / f"glm_ocr_v1_page_{p}.md"),
    "Nanonets-OCR2 (card prompt)": lambda d, p: _read(d / f"nanonets_v1_page_{p}.md"),
    "Nanonets-OCR2 (verbatim prompt)": lambda d, p: _read(d / f"nanonets_v2_page_{p}.md"),
}


def _read(path):
    return path.read_text() if path.exists() else None


def _trocr(path):
    if not path.exists():
        return None
    return "\n".join(line.split("\t", 1)[-1] for line in path.read_text().splitlines())


def split_struck(text):
    """(text without struck words, list of struck words)."""
    struck = re.findall(r"~~(.*?)~~", text)
    return re.sub(r"~~.*?~~", " ", text), [s.strip() for s in struck]


def normalise(text):
    text = re.sub(r"<(signature|watermark)>.*?</\1>", " ", text, flags=re.S | re.I)
    text = re.sub(r"<[^>]+>", " ", text)                     # html table tags
    text = re.sub(r"[*#]+", " ", text)                        # markdown bold / headings
    text = re.sub(r"page\s*no\.?\s*\d*\s*\.?", " ", text, flags=re.I)  # printed footer
    text = re.sub(r"\s+", " ", text)
    text = re.sub(r"\s+([.,:;)\]])", r"\1", text)             # "word ." -> "word."
    text = re.sub(r"([(\[])\s+", r"\1", text)                 # "( x" -> "(x"
    text = re.sub(r"\[(\w)\]", r"[ \1 ]", text)              # "[b]" -> "[ b ]"
    return text.strip()


def edit_distance(a, b):
    previous = list(range(len(b) + 1))
    for i, ca in enumerate(a, 1):
        current = [i]
        for j, cb in enumerate(b, 1):
            current.append(min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (ca != cb)))
        previous = current
    return previous[-1]


def words(text):
    return [w for w in re.findall(r"[A-Za-z0-9/]+", text.lower()) if w]


def score(truth_raw, predicted_raw, checks):
    truth_text, truth_struck = split_struck(truth_raw)
    pred_text, pred_struck = split_struck(predicted_raw)
    truth, pred = normalise(truth_text), normalise(pred_text)
    distance = edit_distance(truth, pred)
    t_words, p_words = Counter(words(truth)), Counter(words(pred))
    common = sum((t_words & p_words).values())
    pred_words = set(words(pred))
    spelling = [(w, w.lower() in pred_words) for w in checks.get("spelling", [])]
    labels = [(rx, bool(re.search(rx, pred, flags=re.I))) for rx in checks.get("label", [])]
    struck = None
    if truth_struck:
        struck = "marked: " + ", ".join(pred_struck) if pred_struck else "not marked"
        dropped = all(w.lower() not in pred_words for w in truth_struck)
        struck += " (struck word left out)" if dropped and not pred_struck else ""
    return {
        "char_acc": max(0.0, 1 - distance / max(1, len(truth))),
        "word_rec": common / max(1, sum(t_words.values())),
        "word_prec": common / max(1, sum(p_words.values())),
        "spelling": spelling,
        "labels": labels,
        "struck": struck,
    }


def main():
    results = Path(sys.argv[1])
    truth_dir = Path(sys.argv[2]) if len(sys.argv) > 2 else Path(__file__).parent / "ground_truth"
    checks = json.loads((truth_dir / "checks.json").read_text())
    summary = {}
    print("# OCR scores against the hand-checked pages\n")
    for name, load in READERS.items():
        rows = []
        for page in PAGES:
            predicted = load(results, page)
            if predicted is None:
                continue
            truth = (truth_dir / f"page_{page}.txt").read_text()
            rows.append((page, score(truth, predicted, checks.get(f"page_{page}", {}))))
        if not rows:
            continue
        print(f"## {name}\n")
        print("| page | char acc | word recall | word precision | spelling kept | labels found | crossed-out |")
        print("|---|---|---|---|---|---|---|")
        for page, r in rows:
            spelling = ", ".join(f"{w} {'✓' if ok else '✗'}" for w, ok in r["spelling"]) or "—"
            labels = f"{sum(ok for _, ok in r['labels'])}/{len(r['labels'])}" if r["labels"] else "—"
            print(f"| {page} | {r['char_acc']:.1%} | {r['word_rec']:.1%} | {r['word_prec']:.1%} | "
                  f"{spelling} | {labels} | {r['struck'] or '—'} |")
        n = len(rows)
        mean = {k: sum(r[k] for _, r in rows) / n for k in ("char_acc", "word_rec", "word_prec")}
        kept = sum(ok for _, r in rows for _, ok in r["spelling"])
        total = sum(len(r["spelling"]) for _, r in rows)
        found = sum(ok for _, r in rows for _, ok in r["labels"])
        all_labels = sum(len(r["labels"]) for _, r in rows)
        summary[name] = (mean, kept, total, found, all_labels)
        print()
    print("## Summary (mean of the pages)\n")
    print("| reader | char acc | word recall | word precision | misspellings kept | labels found |")
    print("|---|---|---|---|---|---|")
    for name, (mean, kept, total, found, all_labels) in summary.items():
        print(f"| {name} | {mean['char_acc']:.1%} | {mean['word_rec']:.1%} | {mean['word_prec']:.1%} | "
              f"{kept}/{total} | {found}/{all_labels} |")


if __name__ == "__main__":
    main()
