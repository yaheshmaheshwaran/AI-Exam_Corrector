"""Starts the whole OCR server on Kaggle and prints the address to paste into Marklume.

Order (memory shares proven in Phase 0b, T4 x2):
  1. vLLM PaddleOCR-VL 1.6 on GPU 0 (0.5) and vLLM Nanonets-OCR2-3B on GPU 1 (0.88), in parallel
  2. Paddle service (paddle-env): layout + PP-OCRv5 lines, GPU 0
  3. This server (FastAPI + TrOCR on GPU 0), then a cloudflared quick tunnel
Then it keeps watching: the cell stays busy (so Kaggle does not stop an idle session) and a part
that stops is reported with the reason from its log, and restarted once.
"""
import json
import os
import re
import secrets
import shutil
import signal
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import config  # noqa: E402
import services  # noqa: E402
from pipeline.clients import is_up  # noqa: E402

CLOUDFLARED = f"{config.ROOT}/bin/cloudflared"


def start_paddle_service():
    log = open(f"{services.LOGS}/paddle-service.log", "a")
    return subprocess.Popen([config.PADDLE_PY, f"{HERE}/paddle_service.py"], stdout=log, stderr=subprocess.STDOUT,
                            env=services.clean_env(CUDA_VISIBLE_DEVICES="0"), start_new_session=True, cwd=HERE)


def start_app(key):
    log = open(f"{services.LOGS}/app.log", "a")
    env = dict(os.environ, MARKLUME_KEY=key, CUDA_VISIBLE_DEVICES="0,1")
    return subprocess.Popen([sys.executable, "-m", "uvicorn", "app:asgi", "--host", "127.0.0.1",
                             "--port", str(config.APP_PORT), "--workers", "1", "--timeout-keep-alive", "75"],
                            stdout=log, stderr=subprocess.STDOUT, env=env, start_new_session=True, cwd=HERE)


def _wait_for(proc, log_path, pattern, limit):
    t = time.time()
    while time.time() - t < limit:
        found = re.search(pattern, open(log_path).read())
        if found:
            return found.group(found.re.groups)      # the last group, or the whole match
        if proc.poll() is not None:
            return None
        time.sleep(2)
    return None


def _cloudflare():
    log_path = f"{services.LOGS}/tunnel.log"
    proc = subprocess.Popen([CLOUDFLARED, "tunnel", "--no-autoupdate", "--url", f"http://127.0.0.1:{config.APP_PORT}"],
                            stdout=open(log_path, "w"), stderr=subprocess.STDOUT, start_new_session=True)
    url = _wait_for(proc, log_path, r"https://[a-z0-9-]+\.trycloudflare\.com", 90)
    if not url:
        services.stop(proc)
    return proc, url, open(log_path).read()[-400:]


def _localhost_run():
    """Second free tunnel, over ssh, no account needed."""
    if not shutil.which("ssh"):
        subprocess.run("apt-get -qq update && apt-get -qq install -y openssh-client", shell=True,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    log_path = f"{services.LOGS}/tunnel-lhr.log"
    proc = subprocess.Popen(["ssh", "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null",
                             "-o", "ServerAliveInterval=30", "-o", "ExitOnForwardFailure=yes",
                             "-R", f"80:127.0.0.1:{config.APP_PORT}", "nokey@localhost.run"],
                            stdin=subprocess.DEVNULL, stdout=open(log_path, "w"), stderr=subprocess.STDOUT,
                            start_new_session=True)
    # Its free domain changes from time to time (lhr.life, ...), so take the address from the line
    # "<host> tunneled with tls termination, https://<host>" whatever the domain is.
    url = _wait_for(proc, log_path, r"tunneled with tls termination, (https://[A-Za-z0-9.-]+)", 60)
    if not url:
        services.stop(proc)
    return proc, url, open(log_path).read()[-400:]


def start_tunnel():
    """Cloudflare's quick tunnel, retried (it refuses with 429 when Kaggle's shared address has
    asked too often), then localhost.run."""
    notes = []
    for attempt, pause in enumerate((0, 20, 45, 90), start=1):
        time.sleep(pause)
        proc, url, tail = _cloudflare()
        if url:
            return proc, url
        notes.append(f"cloudflare attempt {attempt}: {tail.strip().splitlines()[-1] if tail.strip() else 'no output'}")
        print("  " + notes[-1], flush=True)
    proc, url, tail = _localhost_run()
    if url:
        return proc, url
    links = [l.strip() for l in open(f"{services.LOGS}/tunnel-lhr.log").read().splitlines() if "https://" in l]
    notes.append("localhost.run: " + (" | ".join(links) or tail.strip()[-300:]))
    raise RuntimeError("no tunnel could be opened:\n" + "\n".join(notes))


def _key():
    """One key per Kaggle session, kept on disk, so running the cell again keeps the same address key."""
    path = f"{config.ROOT}/key.txt"
    if os.environ.get("MARKLUME_KEY"):
        return os.environ["MARKLUME_KEY"]
    if not os.path.exists(path):
        open(path, "w").write(secrets.token_urlsafe(12))
    return open(path).read().strip()


def _stop_matching(pattern):
    """Stops every process whose command line contains pattern, with its whole process group
    (a vLLM server's engine runs in child processes)."""
    found = subprocess.run(["pgrep", "-f", "--", pattern], capture_output=True, text=True).stdout.split()
    for pid in found:
        try:
            group = os.getpgid(int(pid))
            if group != os.getpgid(0):                     # never this launcher's own group
                os.killpg(group, signal.SIGTERM)
        except (ProcessLookupError, PermissionError):
            pass
    if found:
        time.sleep(5)


class Running:
    """Stands in for a process that was already running when this cell started again."""
    def poll(self):
        return None


def main():
    os.makedirs(services.LOGS, exist_ok=True)
    key = _key()
    t0 = time.time()
    vl_url = f"http://127.0.0.1:{config.PADDLE_VL_PORT}/v1/models"
    nano_url = f"http://127.0.0.1:{config.NANONETS_PORT}/v1/models"
    paddle_url = f"http://127.0.0.1:{config.PADDLE_SERVICE_PORT}/health"
    app_url = f"http://127.0.0.1:{config.APP_PORT}/k/{key}/health"
    procs = {}
    # Anything already running (this cell was run again) is reused, never started twice.
    procs["paddle-vl"] = Running() if is_up(vl_url) else services.vllm(
        config.PADDLE_VL, "0", config.PADDLE_VL_PORT, config.PADDLE_VL_UTIL, config.PADDLE_VL_NAME,
        ("--max-num-batched-tokens", "16384", "--no-enable-prefix-caching", "--trust-request-mm-kwargs"))
    procs["nanonets"] = Running() if is_up(nano_url) else services.vllm(
        config.NANONETS, "1", config.NANONETS_PORT, config.NANONETS_UTIL, "nanonets",
        ("--max-model-len", "8192", "--max-num-seqs", "4"))
    print("Starting the readers (first start downloads Nanonets, about 7.5 GB) ...", flush=True)
    services.wait_up(vl_url, procs["paddle-vl"], config.PADDLE_VL_NAME, 1800)
    print(f"  PaddleOCR-VL up ({time.time() - t0:.0f} s)", flush=True)
    services.wait_up(nano_url, procs["nanonets"], "nanonets", 1800)
    print(f"  Nanonets up ({time.time() - t0:.0f} s)", flush=True)
    procs["paddle-service"] = Running() if is_up(paddle_url) else start_paddle_service()
    services.wait_up(paddle_url, procs["paddle-service"], "paddle-service", 900)
    print(f"  Layout + line finder up ({time.time() - t0:.0f} s)", flush=True)
    # The app is always restarted, so a re-run loads the newest server code (the big models above
    # keep running). Its on-demand backup reader goes with it; the new app starts it again if needed.
    _stop_matching("uvicorn app:asgi")
    _stop_matching("--served-model-name glm-ocr")
    time.sleep(3)
    procs["app"] = start_app(key)
    services.wait_up(app_url, procs["app"], "app", 900)
    print(f"  Spelling check + server up ({time.time() - t0:.0f} s)", flush=True)
    subprocess.run(["pkill", "-f", "cloudflared tunnel"])
    subprocess.run(["pkill", "-f", "nokey@localhost.run"])
    print("Opening the tunnel ...", flush=True)
    procs["tunnel"], url = start_tunnel()
    address = f"{url}/k/{key}"
    print("\n" + "=" * 72)
    print("  PASTE THIS INTO MARKLUME -> Settings -> OCR server address:\n")
    print(f"  {address}\n")
    print("  Keep this tab open. The address changes every time the server starts.")
    print("=" * 72 + "\n", flush=True)
    json.dump({"address": address}, open(f"{config.ROOT}/address.json", "w"))

    restarted = set()
    starters = {"paddle-service": start_paddle_service, "app": lambda: start_app(key)}
    while True:
        time.sleep(60)
        down = [name for name, p in procs.items() if p.poll() is not None]
        health = "?"
        if is_up(f"http://127.0.0.1:{config.APP_PORT}/k/{key}/health"):
            try:
                import urllib.request
                h = json.load(urllib.request.urlopen(f"http://127.0.0.1:{config.APP_PORT}/k/{key}/health", timeout=10))
                health = f"pages done {h['pages_done']}, models {'OK' if h['ok'] else h['models']}"
            except Exception as e:
                health = f"health check failed: {e}"
        print(time.strftime("%H:%M:%S"), "running" if not down else f"STOPPED: {down}", "|", health, flush=True)
        for name in down:
            log_name = {"paddle-vl": config.PADDLE_VL_NAME}.get(name, name)
            print(f"--- {name} stopped. Reason from its log:\n{services.root_cause(log_name)}", flush=True)
            if name == "tunnel":      # the tunnel may drop at any time; always reopen it
                try:
                    procs["tunnel"], url = start_tunnel()
                    print(f"NEW ADDRESS (paste again into Marklume): {url}/k/{key}", flush=True)
                except RuntimeError as e:
                    print(f"    tunnel could not be reopened, trying again in a minute:\n{e}", flush=True)
            elif name in starters and name not in restarted:
                restarted.add(name)
                procs[name] = starters[name]()
                print(f"    restarted {name}", flush=True)
            else:
                procs.pop(name)      # reported once; it stays down (restart the notebook cell)
                print(f"    {name} stays down: run the start cell again", flush=True)


if __name__ == "__main__":
    main()
