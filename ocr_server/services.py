"""Starts and stops the model servers. Used by launcher.py (always-on models) and app.py (GLM-OCR,
the backup reader, started only when Nanonets fails, then stopped when idle)."""
import os
import signal
import subprocess
import threading
import time

import config
from pipeline.clients import ReaderError, is_up

LOGS = f"{config.ROOT}/logs"


def clean_env(**extra):
    """Kaggle's PYTHONPATH points at the system packages; the separate environments must not see them."""
    env = dict(os.environ)
    env.pop("PYTHONPATH", None)
    env.update({k: str(v) for k, v in extra.items()})
    return env


def vllm(model, gpu, port, util, name, extra=()):
    os.makedirs(LOGS, exist_ok=True)
    log = open(f"{LOGS}/{name}.log", "a")
    return subprocess.Popen(
        [config.VLLM_BIN, "serve", model, "--dtype", "half", "--trust-remote-code", "--port", str(port),
         "--gpu-memory-utilization", str(util), "--served-model-name", name, *extra],
        stdout=log, stderr=subprocess.STDOUT, env=clean_env(CUDA_VISIBLE_DEVICES=gpu),
        start_new_session=True)   # own process group: stopping it stops the engine children too


def root_cause(name):
    """The lines of a log that say what went wrong, not just how it ended."""
    try:
        lines = open(f"{LOGS}/{name}.log").read().splitlines()
    except OSError:
        return "(no log)"
    keys = ("Error", "error:", "ERROR", "must be", "not enough", "insufficient", "memory", "exceeds")
    keep = [l for l in lines if any(k in l for k in keys)]
    return "\n".join(keep[-20:])[-2500:] or "\n".join(lines[-30:])[-2500:]


def wait_up(url, proc, name, limit):
    t = time.time()
    while not is_up(url):
        if proc.poll() is not None:
            raise ReaderError(f"{name} stopped while starting:\n{root_cause(name)}")
        if time.time() - t > limit:
            raise ReaderError(f"{name} did not start within {limit} s")
        time.sleep(3)
    return round(time.time() - t, 1)


def stop(proc):
    if proc and proc.poll() is None:
        try:
            os.killpg(proc.pid, signal.SIGTERM)
            proc.wait(60)
        except Exception:
            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except Exception:
                pass


class Backup:
    """GLM-OCR on GPU 0, started on demand. Typed documents are scanned once per exam, and the main
    reader rarely fails, so it does not hold GPU memory the rest of the time."""

    IDLE_S = 15 * 60

    def __init__(self):
        self.proc, self.last_used = None, 0.0
        self.lock = threading.Lock()
        threading.Thread(target=self._reaper, daemon=True).start()

    @property
    def url(self):
        return f"http://127.0.0.1:{config.GLM_PORT}/v1/models"

    def ensure_up(self):
        with self.lock:
            self.last_used = time.time()
            if self.proc and self.proc.poll() is None and is_up(self.url):
                return
            stop(self.proc)
            self.proc = vllm(config.GLM_OCR, "0", config.GLM_PORT, config.GLM_UTIL, "glm-ocr",
                             ("--max-model-len", "8192", "--max-num-seqs", "2"))
            try:
                wait_up(self.url, self.proc, "glm-ocr", 900)
            except ReaderError:
                stop(self.proc)
                self.proc = None
                raise

    def touch(self):
        self.last_used = time.time()

    def running(self):
        return bool(self.proc and self.proc.poll() is None)

    def _reaper(self):
        while True:
            time.sleep(60)
            with self.lock:
                if self.running() and time.time() - self.last_used > self.IDLE_S:
                    stop(self.proc)
                    self.proc = None
