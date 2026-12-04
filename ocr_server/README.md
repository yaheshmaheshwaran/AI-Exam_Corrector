# Marklume OCR server

Marklume uses this server to read scanned pages. It runs on Kaggle (T4×2) for now, and the
plan is to move it to a college GPU later. The full plan is in
`~/.claude/plans/paddleocr-vl-main-document-giggly-meadow.md`.

## Models

These roles were agreed after the Phase 0 scores.

| Model | Job | GPU |
|---|---|---|
| Nanonets-OCR2-3B (verbatim prompt) | Main reader: the page text, handwritten and typed | 1 (alone, 0.88) |
| PaddleOCR-VL 1.6 | Layout: blocks, positions, formula LaTeX, tables, drawings (its text is not used) | 0 (0.5) |
| PP-OCRv5 detection | Line boxes, used to place the reader's text on the page | 0 |
| TrOCR Large handwritten | Spelling check: words it spells slightly differently are flagged "possible misspelling", never changed | 0 |
| GLM-OCR | Backup reader. Started only when Nanonets fails, returns nothing or gets stuck; stops after 15 min idle | 0 (0.3) |

Before any model reads a page, the examiner's red ink is removed on a copy. Crossed-out writing
is flagged ("may be crossed out", or `struck_by_reader`) and never removed. Writing that the reader
left out is returned in `missed_rows`, using TrOCR's reading, so it is never lost without notice.

## Running it on Kaggle

1. **Once:** import `kaggle/marklume_ocr_cache.ipynb` and set the accelerator to GPU T4 ×2 and
   Internet on. Then choose **Save Version → Save & Run All**. It runs for about 40–60 minutes and
   saves the installed tools and the small models.
2. **Every time:** import `kaggle/marklume_ocr_server.ipynb`.
   - The first time only, attach the cache: **Add Input → Your Work → Notebooks** → the cache notebook.
   - Then choose **Run all**. Start-up takes about 10–15 minutes, which includes downloading Nanonets.
   - The last cell prints the address to paste into Marklume → Settings. Keep that tab open.

The address has the form `https://<random>.trycloudflare.com/k/<key>`. The key is part of it, so
nobody can use the server without the full address. To check it, open `<address>/health` in a
browser.

## API (`scan:v1`)

- `POST <address>/jobs` takes `{"kind": "handwritten"|"typed", "image": "<base64 JPEG>"}` and
  returns `{"id"}`. `GET <address>/jobs/<id>` returns `{"state": "queued"|"running"|"done"|"failed"}`
  plus `result` or `error`. **Marklume uses these:** it sends a page, then checks back every 2 s, so no
  single request has to finish within the tunnel's 100-second limit. Jobs are kept for 30 minutes.
- `GET  <address>/health` reports which models are up, GPU memory and versions.
- `POST <address>/scan/handwritten-page` takes `{"image": "<base64 JPEG>"}` and returns the page:
  - `lines[]`: text, `box` (0–1 of the page), `rows`, `indent`, `region_id`,
    `possible_misspellings`, `may_be_crossed_out`, `struck_by_reader`, `match`;
  - `regions[]`: from PaddleOCR-VL;
  - `diagrams[]`;
  - `missed_rows[]`;
  - `edge_rows[]`: the facing page;
  - `warnings[]` and `timings`.
- `POST <address>/scan/typed-page` takes `{"image": ...}` and returns `markdown`, plus `lines[]`
  (table rows are kept one per line).

Send one page per request. The server reads up to 4 pages at the same time.

## Building the app without Kaggle (replay server)

The replay server serves saved page results instead of running models, so the app can be built and
tested on a Mac with no GPU and no GPU hours:

```
cd ocr_server
MARKLUME_KEY=dev MARKLUME_REPLAY=eval/scan-2026-12-04 .venv/bin/python -m uvicorn app:asgi --host 127.0.0.1 --port 8000
```

In Marklume → Settings → Reading server, paste `http://127.0.0.1:8000/k/dev`. The replay folder holds
`pages/<name>.jpg` and `result/<name>.json`. A page the app sends is matched to the most similar
saved page image, so it only knows the pages that were scanned on Kaggle.

## Code

| File | Role |
|---|---|
| `app.py` | FastAPI routes; reader with backup |
| `launcher.py` | Starts everything on Kaggle and prints the address |
| `paddle_service.py` | Layout and line boxes. Runs in its own environment, because Paddle and PyTorch can't share a process |
| `services.py` | vLLM processes, and the on-demand backup |
| `pipeline/markdown.py` | Reader Markdown → lines, tables, diagrams, struck words |
| `pipeline/rows.py` | Line boxes → rows; facing-page slivers |
| `pipeline/align.py` | Places each reader line on its rows |
| `pipeline/spelling.py` | "Possible misspelling" flags |
| `pipeline/strike.py` | "May be crossed out" check |
| `pipeline/ink.py` | Red-ink removal |
| `pipeline/combine.py` | Builds the page result |

Tests run on a Mac, with no GPU:

```
cd ocr_server && uv venv .venv --python 3.12 && uv pip install --python .venv/bin/python numpy pillow opencv-python-headless fastapi uvicorn rapidfuzz pytest httpx
.venv/bin/python -m pytest tests
```

`tests/test_real_pages.py` uses the Phase 0b outputs in `eval/` (a real student's script, so they
are not committed). When the eval folder is missing, those tests are skipped.

After changing any server file, run `python3 kaggle/make_notebooks.py`. The server notebook
carries the code inside it.

## History

- **Phase 0 (2026-12-03):** Nanonets was best: 99.1% of characters right and 5/5 labels. Scores are in
  `eval/spike-2026-12-03/scores.md`.
- **Phase 0b:** all models loaded together on T4×2, taking about 13 s per page (the Nanonets
  reader sets the pace).
