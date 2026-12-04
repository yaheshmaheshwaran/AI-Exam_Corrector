"""Calls to the local model servers: vLLM (Nanonets, GLM-OCR) and the Paddle service."""
import base64
import json
import time
import urllib.error
import urllib.request

import config


class ReaderError(RuntimeError):
    pass


def _post(url, payload, timeout):
    request = urllib.request.Request(url, json.dumps(payload).encode(), {"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(request, timeout=timeout) as reply:
            return json.load(reply)
    except urllib.error.HTTPError as e:
        raise ReaderError(f"{url}: HTTP {e.code}: {e.read()[:300]!r}") from e
    except (urllib.error.URLError, TimeoutError, OSError) as e:
        raise ReaderError(f"{url}: {e}") from e


def read_page(port, model_name, jpeg_bytes, prompt, max_tokens=config.MAX_TOKENS, timeout=config.READER_TIMEOUT_S):
    """One page through a vLLM vision model. Returns {"text", "finish_reason", "tokens", "seconds"}."""
    image = "data:image/jpeg;base64," + base64.b64encode(jpeg_bytes).decode()
    t = time.time()
    reply = _post(f"http://127.0.0.1:{port}/v1/chat/completions", {
        "model": model_name, "temperature": 0, "max_tokens": max_tokens,
        "messages": [{"role": "user", "content": [
            {"type": "image_url", "image_url": {"url": image}},
            {"type": "text", "text": prompt}]}]}, timeout)
    choice = reply["choices"][0]
    return {"text": choice["message"].get("content") or "", "finish_reason": choice.get("finish_reason"),
            "tokens": reply.get("usage", {}).get("completion_tokens"), "seconds": round(time.time() - t, 2)}


def analyze_page(image_path, timeout=config.PADDLE_TIMEOUT_S):
    """Layout blocks + line boxes from the Paddle service (paddle_service.py)."""
    return _post(f"http://127.0.0.1:{config.PADDLE_SERVICE_PORT}/analyze", {"path": image_path}, timeout)


def is_up(url, timeout=5):
    try:
        with urllib.request.urlopen(url, timeout=timeout):
            return True
    except Exception:
        return False
