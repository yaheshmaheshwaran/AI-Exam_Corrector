"""Starts both vLLM servers, then runs every worker in parallel; samples GPU memory throughout."""
import base64, json, os, signal, subprocess, threading, time, urllib.request
from concurrent.futures import ThreadPoolExecutor
W = "/kaggle/working/together"
pages = json.load(open(f"{W}/pages.json"))
clean = dict(os.environ); clean.pop("PYTHONPATH", None)
VLLM = "/kaggle/working/vllm-env/bin/vllm"
PROMPT = ("Extract the text from the above document exactly as written, as if you were reading it naturally. "
          "This is a student's handwritten exam answer: copy every word letter by letter, keep every spelling "
          "mistake, grammar mistake and abbreviation exactly as written, and never correct, complete or improve "
          "anything. Mark struck-through words with ~~ ~~. Return the tables in html format. Return the equations "
          "in LaTeX representation.")
report = {"pages": len(pages), "ok": False}
peak = {}
stop = threading.Event()

def sample():
    while not stop.is_set():
        out = subprocess.run(["nvidia-smi", "--query-gpu=index,memory.used", "--format=csv,noheader,nounits"],
                             capture_output=True, text=True).stdout
        for line in out.strip().splitlines():
            i, used = [x.strip() for x in line.split(",")]
            peak[i] = max(peak.get(i, 0), int(used))
        time.sleep(0.5)

def serve(model, gpu, port, util, name, extra=()):
    log = open(f"{W}/{name}.log", "w")
    return subprocess.Popen([VLLM, "serve", model, "--dtype", "half", "--trust-remote-code", "--port", str(port),
                             "--gpu-memory-utilization", str(util),
                             "--served-model-name", name, *extra],
                            stdout=log, stderr=subprocess.STDOUT, env=dict(clean, CUDA_VISIBLE_DEVICES=gpu),
                            start_new_session=True)   # own process group: stopping it stops every child

def root_cause(path):
    """The lines of a vLLM log that say what went wrong, not just how it ended."""
    lines = open(path).read().splitlines()
    keep = [l for l in lines if any(k in l for k in ("Error", "error:", "ERROR", "must be", "not enough",
                                                     "insufficient", "Insufficient", "memory", "exceeds", "ValueError"))]
    return "\n".join(keep[-25:])[-3000:] or "\n".join(lines[-40:])[-3000:]

def wait_up(port, proc, name, limit=1500):
    t = time.time()
    while True:
        if proc.poll() is not None:
            raise RuntimeError(f"{name} server exited. Root cause lines:\n" + root_cause(f"{W}/{name}.log"))
        try:
            urllib.request.urlopen(f"http://127.0.0.1:{port}/v1/models", timeout=5); return round(time.time() - t, 1)
        except Exception:
            if time.time() - t > limit:
                raise RuntimeError(f"{name} did not start")
            time.sleep(5)

def kill(proc):
    if proc and proc.poll() is None:
        os.killpg(proc.pid, signal.SIGTERM)
        try:
            proc.wait(60)
        except Exception:
            os.killpg(proc.pid, signal.SIGKILL)

def nanonets(path):
    body = json.dumps({"model": "nanonets", "temperature": 0, "max_tokens": 4096, "messages": [{"role": "user", "content": [
        {"type": "image_url", "image_url": {"url": "data:image/jpeg;base64," + base64.b64encode(open(path, "rb").read()).decode()}},
        {"type": "text", "text": PROMPT}]}]}).encode()
    t = time.time()
    reply = json.load(urllib.request.urlopen(urllib.request.Request(
        "http://127.0.0.1:8011/v1/chat/completions", body, {"Content-Type": "application/json"}), timeout=600))
    text = reply["choices"][0]["message"]["content"] or ""
    open(f"{W}/nanonets_{os.path.basename(path)[:-4]}.md", "w").write(text)
    return {"page": os.path.basename(path)[:-4], "nanonets_s": round(time.time() - t, 2),
            "tokens": reply["usage"]["completion_tokens"]}

threading.Thread(target=sample, daemon=True).start()
paddle_srv = nano_srv = None
try:
    # GPU 0: PaddleOCR-VL server (0.5) + Paddle layout/line models + TrOCR in the other half.
    # GPU 1: Nanonets alone. Its 7.5 GB of weights plus image activations did not fit in 0.55.
    paddle_srv = serve("PaddlePaddle/PaddleOCR-VL-1.6", "0", 8010, 0.5, "PaddleOCR-VL-1.6-0.9B",
                       ("--max-num-batched-tokens", "16384", "--no-enable-prefix-caching", "--trust-request-mm-kwargs"))
    nano_srv = serve("nanonets/Nanonets-OCR2-3B", "1", 8011, 0.88, "nanonets",
                     ("--max-model-len", "8192", "--max-num-seqs", "4"))
    report["paddle_server_start_s"] = wait_up(8010, paddle_srv, "PaddleOCR-VL-1.6-0.9B")
    report["nanonets_server_start_s"] = wait_up(8011, nano_srv, "nanonets")
    report["memory_after_servers_mb"] = dict(peak)

    paddle = subprocess.Popen(["/kaggle/working/paddle-env/bin/python", f"{W}/paddle_worker.py"], env=clean,
                              stdout=subprocess.PIPE, stderr=open(f"{W}/paddle_worker.err", "w"), text=True)
    trocr = subprocess.Popen(["python", f"{W}/trocr_worker.py"], stdout=subprocess.PIPE,
                             stderr=open(f"{W}/trocr_worker.err", "w"), text=True)
    # Wait until both workers have loaded before the clock starts. Libraries print their own
    # messages too, so skip anything that is not one of our JSON lines.
    def first_json(stream, name):
        for line in stream:
            if line.startswith("{"):
                return json.loads(line)
        raise RuntimeError(f"{name} worker stopped before loading; see {name}_worker.err")
    report.update(first_json(paddle.stdout, "paddle")); report.update(first_json(trocr.stdout, "trocr"))
    t = time.time()
    with ThreadPoolExecutor(4) as pool:
        nano = list(pool.map(nanonets, pages))
    paddle_rows = [json.loads(l) for l in paddle.stdout.read().splitlines() if l.startswith("{")]
    trocr_rows = [json.loads(l) for l in trocr.stdout.read().splitlines() if l.startswith("{")]
    paddle.wait(); trocr.wait()
    wall = time.time() - t
    report["wall_s_all_pages"] = round(wall, 1)
    report["wall_s_per_page"] = round(wall / len(pages), 2)
    report["nanonets"] = nano
    report["paddle"] = paddle_rows
    report["trocr"] = trocr_rows
    report["ok"] = len(paddle_rows) == len(pages) and len([r for r in trocr_rows if "page" in r]) == len(pages)
    if not report["ok"]:
        report["paddle_err"] = open(f"{W}/paddle_worker.err").read()[-1500:]
        report["trocr_err"] = open(f"{W}/trocr_worker.err").read()[-1500:]
except Exception as e:
    report["error"] = f"{type(e).__name__}: {e}"
finally:
    stop.set(); kill(paddle_srv); kill(nano_srv)
    report["peak_gpu_mb"] = peak
    json.dump(report, open(f"{W}/report.json", "w"), indent=1)
    print(json.dumps(report, indent=1))
