"""Paddle service: PaddleOCR-VL 1.6 layout + PP-OCRv5 line boxes, on GPU 0.

Runs in its own environment (paddle-env) and process, because PaddlePaddle and PyTorch break each
other when they share one. Standard library HTTP only, so the environment needs nothing extra.

POST /analyze {"path": "/abs/page.jpg"} ->
    {"width", "height", "boxes": [[x1,y1,x2,y2], ...], "blocks": [parsing_res_list entries], "seconds"}
GET  /health -> {"ok": true}
"""
import json
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

sys.path.insert(0, __file__.rsplit("/", 1)[0])
import config  # noqa: E402

from paddleocr import PaddleOCRVL, TextDetection  # noqa: E402

LAYOUT = PaddleOCRVL(pipeline_version="v1.6", device="gpu:0", vl_rec_backend="vllm-server",
                     vl_rec_server_url=f"http://127.0.0.1:{config.PADDLE_VL_PORT}/v1",
                     vl_rec_api_model_name=config.PADDLE_VL_NAME)
LINES = TextDetection(model_name=config.LINE_DETECTOR, device="gpu:0")
LOCK = threading.Lock()       # one page at a time on the GPU


def _plain(value):
    """Paddle results hold numpy values; make them JSON."""
    if hasattr(value, "tolist"):
        return value.tolist()
    if isinstance(value, dict):
        return {k: _plain(v) for k, v in value.items()}
    if isinstance(value, (list, tuple)):
        return [_plain(v) for v in value]
    return value


def analyze(path):
    t = time.time()
    with LOCK:
        boxes = []
        for res in LINES.predict(path, batch_size=1):
            data = res.json.get("res", res.json)
            for poly in data.get("dt_polys", []):
                xs = [p[0] for p in poly]
                ys = [p[1] for p in poly]
                boxes.append([int(min(xs)), int(min(ys)), int(max(xs)), int(max(ys))])
        lines_s = time.time() - t
        blocks, width, height = [], None, None
        for res in LAYOUT.predict(path):
            data = res.json.get("res", res.json)
            width, height = data.get("width"), data.get("height")
            for block in data.get("parsing_res_list", []):
                blocks.append({k: _plain(block.get(k)) for k in
                               ("block_label", "block_content", "block_bbox", "block_id", "block_order")})
    boxes.sort(key=lambda b: (b[1], b[0]))
    return {"width": width, "height": height, "boxes": boxes, "blocks": blocks,
            "seconds": {"lines": round(lines_s, 2), "layout": round(time.time() - t - lines_s, 2)}}


class Handler(BaseHTTPRequestHandler):
    def _send(self, code, payload):
        body = json.dumps(payload).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        self._send(200, {"ok": True}) if self.path == "/health" else self._send(404, {"error": "not found"})

    def do_POST(self):
        if self.path != "/analyze":
            return self._send(404, {"error": "not found"})
        try:
            request = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
            self._send(200, analyze(request["path"]))
        except Exception as e:  # the page fails, the service stays up
            self._send(500, {"error": f"{type(e).__name__}: {e}"})

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    print(json.dumps({"paddle_service": "ready", "port": config.PADDLE_SERVICE_PORT}), flush=True)
    ThreadingHTTPServer(("127.0.0.1", config.PADDLE_SERVICE_PORT), Handler).serve_forever()
