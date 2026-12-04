"""Paddle environment: PaddleOCR-VL layout (through the vLLM server) + PP-OCRv5 lines, page by page."""
import json, os, sys, time
W = "/kaggle/working/together"
pages = json.load(open(f"{W}/pages.json"))
from paddleocr import PaddleOCRVL, TextDetection
t = time.time()
layout = PaddleOCRVL(pipeline_version="v1.6", device="gpu:0", vl_rec_backend="vllm-server",
                     vl_rec_server_url="http://127.0.0.1:8010/v1", vl_rec_api_model_name="PaddleOCR-VL-1.6-0.9B")
lines = TextDetection(model_name="PP-OCRv5_server_det", device="gpu:0")
print(json.dumps({"paddle_load_s": round(time.time() - t, 1)}), flush=True)
for path in pages:
    name = os.path.basename(path)[:-4]
    t = time.time()
    boxes = []
    for res in lines.predict(path, batch_size=1):
        data = res.json.get("res", res.json)
        for poly in data.get("dt_polys", []):
            xs = [p[0] for p in poly]; ys = [p[1] for p in poly]
            boxes.append([int(min(xs)), int(min(ys)), int(max(xs)), int(max(ys))])
    boxes.sort(key=lambda b: (b[1], b[0]))
    json.dump(boxes, open(f"{W}/{name}_lines.json.tmp", "w"))
    os.replace(f"{W}/{name}_lines.json.tmp", f"{W}/{name}_lines.json")   # TrOCR starts on this page now
    lines_s = time.time() - t
    t = time.time()
    blocks = {}
    for res in layout.predict(path):
        res.save_to_json(save_path=f"{W}/layout_{name}")
        for block in res.json.get("res", res.json).get("parsing_res_list", []):
            label = block.get("block_label", "?"); blocks[label] = blocks.get(label, 0) + 1
    print(json.dumps({"page": name, "lines_s": round(lines_s, 2), "layout_s": round(time.time() - t, 2),
                      "lines": len(boxes), "blocks": blocks}), flush=True)
