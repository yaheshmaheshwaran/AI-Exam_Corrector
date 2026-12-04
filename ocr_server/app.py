"""Marklume OCR server (FastAPI). Runs on Kaggle behind a cloudflared tunnel; see launcher.py.

Every route sits under /k/<key>/, so the address the teacher pastes into Marklume carries its own
key and nobody who merely guesses the tunnel address can use the server.

GET  /k/<key>/health                -> models up, GPU memory, versions
POST /k/<key>/jobs                  -> {"kind": "handwritten"|"typed", "image": base64 JPEG} => {"id"}
GET  /k/<key>/jobs/<id>             -> {"state": queued|running|done|failed, "result"|"error"}
POST /k/<key>/scan/handwritten-page -> {"image": base64 JPEG}  => page result ("scan:v1", combine.py)
POST /k/<key>/scan/typed-page       -> {"image": base64 JPEG}  => Markdown of a typed page

Marklume uses the jobs routes: send a page, then check back. A page can take longer than the
tunnel's 100-second limit for one request, and a job never runs into it. The direct routes are kept
for the eval scripts.

MARKLUME_REPLAY=<folder> serves saved page results instead of running models (no GPU), for building
the app: the folder holds pages/<name>.jpg and result/<name>.json; a page is matched to the most
similar saved page image.
"""
import base64
import glob
import json
import os
import subprocess
import threading
import time
import uuid
from concurrent.futures import ThreadPoolExecutor
from contextlib import asynccontextmanager

import cv2
import numpy as np
from fastapi import FastAPI, HTTPException
from pydantic import BaseModel

import config
from pipeline import clients, combine, ink, loops, markdown, strike
from pipeline.clients import ReaderError

KEY = os.environ.get("MARKLUME_KEY", "")
FAKE = os.environ.get("MARKLUME_FAKE_MODELS") == "1"     # tests: no GPU, no model servers
REPLAY = os.environ.get("MARKLUME_REPLAY", "")           # app building: saved results, no GPU

POOL = ThreadPoolExecutor(8)          # parts of one page (reader, layout) in parallel
JOB_POOL = ThreadPoolExecutor(4)      # whole pages: the reader serves 4 at once
JOBS = {}
JOBS_LOCK = threading.Lock()
JOB_TTL_S = 30 * 60
STATE = {"spelling": None, "backup": None, "started": time.time(), "pages": 0, "failures": 0}


@asynccontextmanager
async def lifespan(_):
    if not FAKE and not REPLAY:
        from pipeline.handwriting import SpellingReader
        from services import Backup
        STATE["spelling"] = SpellingReader()
        STATE["backup"] = Backup()
    yield


app = FastAPI(title="Marklume OCR server", version=config.SERVER_VERSION, docs_url=None, redoc_url=None,
              lifespan=lifespan)


class KeyPrefix:
    """Accepts only /k/<key>/...; strips the prefix before routing."""

    def __init__(self, inner):
        self.inner = inner

    async def __call__(self, scope, receive, send):
        if scope["type"] == "http":
            prefix = f"/k/{KEY}"
            path = scope.get("path", "")
            if not KEY or not (path == prefix or path.startswith(prefix + "/")):
                await send({"type": "http.response.start", "status": 404,
                            "headers": [(b"content-type", b"application/json")]})
                await send({"type": "http.response.body", "body": b'{"detail":"not found"}'})
                return
            scope = dict(scope, path=path[len(prefix):] or "/", root_path="")
        await self.inner(scope, receive, send)


asgi = KeyPrefix(app)      # what uvicorn serves


class PageIn(BaseModel):
    image: str                 # base64 JPEG (or PNG)


def _decode(b64):
    try:
        data = np.frombuffer(base64.b64decode(b64), np.uint8)
        img = cv2.imdecode(data, cv2.IMREAD_COLOR)
    except Exception:
        img = None
    if img is None:
        raise HTTPException(400, "image is not a readable JPEG/PNG")
    return img


def _jpeg(img):
    return cv2.imencode(".jpg", img, [cv2.IMWRITE_JPEG_QUALITY, 92])[1].tobytes()


def read_text(jpeg, prompt):
    """Main reader, then the backup when it fails, returns nothing or gets stuck."""
    problem = None
    try:
        r = clients.read_page(config.NANONETS_PORT, "nanonets", jpeg, prompt)
        if r["text"].strip() and not loops.looks_stuck(r["text"], r["finish_reason"]):
            return dict(r, model=config.NANONETS, backup_used=False)
        problem = "empty" if not r["text"].strip() else "stuck repeating or cut off"
    except ReaderError as e:
        problem = str(e)
    backup = STATE["backup"]
    if backup is None:
        raise HTTPException(502, f"main reader failed ({problem}); no backup reader available")
    try:
        backup.ensure_up()
        r = clients.read_page(config.GLM_PORT, "glm-ocr", jpeg, config.GLM_PROMPT)
        backup.touch()
    except ReaderError as e:
        raise HTTPException(502, f"main reader failed ({problem}); backup failed ({e})")
    if not r["text"].strip():
        raise HTTPException(502, f"main reader failed ({problem}); backup returned nothing")
    return dict(r, model=config.GLM_OCR, backup_used=True, main_problem=problem)


def _layout_and_check(clean, path):
    t = time.time()
    found = clients.analyze_page(path)
    paddle_s = time.time() - t
    t = time.time()
    rgb = cv2.cvtColor(clean, cv2.COLOR_BGR2RGB)
    from PIL import Image
    page = Image.fromarray(rgb)
    texts = STATE["spelling"].read_boxes(page, found["boxes"])
    return found, texts, {"layout_lines_s": round(paddle_s, 2), "spelling_check_s": round(time.time() - t, 2)}


@app.post("/scan/handwritten-page")
def scan_handwritten(page: PageIn):
    return handwritten(page.image)


def handwritten(image_b64):
    if REPLAY:
        return _replay(image_b64)
    if FAKE:
        raise HTTPException(503, "models are not loaded (test mode)")
    started = time.time()
    img = _decode(image_b64)
    clean, red_share = ink.remove_red(img)
    os.makedirs(config.JOBS, exist_ok=True)
    path = f"{config.JOBS}/{uuid.uuid4().hex}.jpg"
    cv2.imwrite(path, clean, [cv2.IMWRITE_JPEG_QUALITY, 95])
    try:
        text_job = POOL.submit(read_text, _jpeg(clean), config.HANDWRITTEN_PROMPT)
        layout_job = POOL.submit(_layout_and_check, clean, path)
        try:
            found, texts, timings = layout_job.result()
        except ReaderError as e:
            STATE["failures"] += 1
            raise HTTPException(502, f"layout/lines failed: {e}")
        reader = text_job.result()
        mask = strike.ink_without_rules(cv2.cvtColor(clean, cv2.COLOR_BGR2GRAY))
        result = combine.build(img.shape[1], img.shape[0], reader, found["boxes"], texts, found["blocks"], mask,
                               dict(timings, reader_s=reader.get("seconds"), total_s=round(time.time() - started, 2)))
        result["red_ink_share"] = round(red_share, 4)
        STATE["pages"] += 1
        return result
    finally:
        try:
            os.remove(path)
        except OSError:
            pass


@app.post("/scan/typed-page")
def scan_typed(page: PageIn):
    return typed(page.image)


def typed(image_b64):
    if REPLAY:
        return _replay(image_b64)
    if FAKE:
        raise HTTPException(503, "models are not loaded (test mode)")
    started = time.time()
    img = _decode(image_b64)
    reader = read_text(_jpeg(img), config.TYPED_PROMPT)
    parsed = markdown.parse(reader["text"])
    STATE["pages"] += 1
    warnings = ([f"main reader failed ({reader.get('main_problem')}); page read by the backup ({reader['model']})"]
                if reader["backup_used"] else [])
    return {"schema": config.SCHEMA, "server_version": config.SERVER_VERSION, "model": reader["model"],
            "page": {"width": img.shape[1], "height": img.shape[0]}, "markdown": reader["text"],
            "lines": [{"order": k + 1, "kind": it.kind, "text": it.text} for k, it in enumerate(parsed.items)],
            "diagrams": parsed.diagrams, "warnings": warnings,
            "timings": {"reader_s": reader.get("seconds"), "total_s": round(time.time() - started, 2)}}


# ---------------------------------------------------------------------------------------------
# Jobs: send a page, then check back
# ---------------------------------------------------------------------------------------------

class JobIn(BaseModel):
    kind: str = "handwritten"   # "handwritten" (answer sheet) or "typed" (question paper, key)
    image: str


def _run_job(job_id, kind, image_b64):
    with JOBS_LOCK:
        JOBS[job_id]["state"] = "running"
    try:
        result = handwritten(image_b64) if kind == "handwritten" else typed(image_b64)
        update = {"state": "done", "result": result}
    except HTTPException as e:
        STATE["failures"] += 1
        update = {"state": "failed", "error": str(e.detail), "status": e.status_code}
    except Exception as e:       # noqa: BLE001 — a page's failure is reported, never kills the server
        STATE["failures"] += 1
        update = {"state": "failed", "error": f"{type(e).__name__}: {e}", "status": 500}
    with JOBS_LOCK:
        JOBS[job_id].update(update, finished=time.time())


def _forget_old_jobs():
    cutoff = time.time() - JOB_TTL_S
    with JOBS_LOCK:
        for job_id in [j for j, job in JOBS.items() if job["created"] < cutoff]:
            del JOBS[job_id]


@app.post("/jobs")
def submit(job: JobIn):
    if job.kind not in ("handwritten", "typed"):
        raise HTTPException(400, "kind must be 'handwritten' or 'typed'")
    _forget_old_jobs()
    job_id = uuid.uuid4().hex
    with JOBS_LOCK:
        JOBS[job_id] = {"state": "queued", "kind": job.kind, "created": time.time()}
    JOB_POOL.submit(_run_job, job_id, job.kind, job.image)
    return {"id": job_id}


@app.get("/jobs/{job_id}")
def check(job_id: str):
    with JOBS_LOCK:
        job = JOBS.get(job_id)
        if job is None:
            raise HTTPException(404, "no such job (finished more than 30 minutes ago, or the server restarted)")
        out = {"id": job_id, "state": job["state"], "kind": job["kind"]}
        if job["state"] == "done":
            out["result"] = job["result"]
        elif job["state"] == "failed":
            out["error"] = job["error"]
            out["status"] = job.get("status", 500)
        return out


# ---------------------------------------------------------------------------------------------
# Replay: saved results, for building the app without a GPU
# ---------------------------------------------------------------------------------------------

_REPLAY_SET = []


def _thumb(img):
    gray = cv2.cvtColor(img, cv2.COLOR_BGR2GRAY) if img.ndim == 3 else img
    return cv2.resize(gray, (48, 64), interpolation=cv2.INTER_AREA).astype(np.float32)


def _replay_set():
    if not _REPLAY_SET:
        for page in sorted(glob.glob(os.path.join(REPLAY, "pages", "*.jpg"))):
            name = os.path.splitext(os.path.basename(page))[0]
            result = os.path.join(REPLAY, "result", name + ".json")
            if os.path.exists(result):
                _REPLAY_SET.append((name, _thumb(cv2.imread(page)), result))
    return _REPLAY_SET


def _replay(image_b64):
    """The saved result of the most similar saved page (a re-rendered page differs in pixels)."""
    thumb = _thumb(_decode(image_b64))
    pages = _replay_set()
    if not pages:
        raise HTTPException(503, f"replay folder has no pages/ + result/: {REPLAY}")
    name, diff, path = min(((n, float(np.abs(t - thumb).mean()), p) for n, t, p in pages), key=lambda x: x[1])
    if diff > 25:
        raise HTTPException(404, f"page is not one of the saved pages (closest {name}, difference {diff:.0f})")
    STATE["pages"] += 1
    result = json.load(open(path))
    result.setdefault("warnings", []).append(f"replayed from saved result {name}")
    return result


def _gpus():
    try:
        out = subprocess.run(["nvidia-smi", "--query-gpu=index,memory.used,memory.total", "--format=csv,noheader,nounits"],
                             capture_output=True, text=True, timeout=10).stdout
        return [dict(zip(("index", "used_mb", "total_mb"), map(int, l.split(",")))) for l in out.strip().splitlines()]
    except Exception:
        return []


@app.get("/health")
def health():
    if REPLAY:
        models = {"nanonets": True, "paddle_vl": True, "layout_lines": True, "spelling_check": True}
    elif FAKE:
        models = {"nanonets": False, "paddle_vl": False, "layout_lines": False, "spelling_check": False}
    else:
        models = {
            "nanonets": clients.is_up(f"http://127.0.0.1:{config.NANONETS_PORT}/v1/models"),
            "paddle_vl": clients.is_up(f"http://127.0.0.1:{config.PADDLE_VL_PORT}/v1/models"),
            "layout_lines": clients.is_up(f"http://127.0.0.1:{config.PADDLE_SERVICE_PORT}/health"),
            "spelling_check": STATE["spelling"] is not None,
        }
    backup = STATE["backup"]
    return {"ok": all(models.values()), "schema": config.SCHEMA, "server_version": config.SERVER_VERSION,
            "models": models, "backup_reader_running": bool(backup and backup.running()),
            "names": {"text": config.NANONETS, "backup": config.GLM_OCR, "layout": config.PADDLE_VL_NAME,
                      "lines": config.LINE_DETECTOR, "spelling_check": config.TROCR},
            "gpus": _gpus(), "pages_done": STATE["pages"], "uptime_s": round(time.time() - STATE["started"]),
            "replay": bool(REPLAY)}
