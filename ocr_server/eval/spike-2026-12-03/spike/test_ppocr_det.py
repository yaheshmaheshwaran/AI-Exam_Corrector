"""PP-OCRv5 text-line detection on GPU 0; saves line boxes for the TrOCR test."""
import json, time, traceback, os
W = "/kaggle/working/spike"
pages = json.load(open(f"{W}/pages.json"))
result = {"test": "ppocrv5_line_detection", "ok": False}
try:
    t = time.time()
    from paddleocr import TextDetection
    model = TextDetection(model_name="PP-OCRv5_server_det", device="gpu:0")
    result["load_s"] = round(time.time() - t, 1)
    per_page = []
    for path in pages:
        t = time.time()
        output = model.predict(path, batch_size=1)
        boxes = []
        for res in output:
            data = res.json.get("res", res.json) if hasattr(res, "json") else {}
            for poly in data.get("dt_polys", []):
                xs = [p[0] for p in poly]; ys = [p[1] for p in poly]
                boxes.append([int(min(xs)), int(min(ys)), int(max(xs)), int(max(ys))])
        boxes.sort(key=lambda b: (b[1], b[0]))
        json.dump(boxes, open(path[:-4] + "_lines.json", "w"))
        per_page.append({"page": os.path.basename(path), "seconds": round(time.time() - t, 2), "lines": len(boxes)})
    result["pages"] = per_page
    result["ok"] = all(p["lines"] > 0 for p in per_page)
    if not result["ok"]:
        result["error"] = "no lines found on at least one page"
except Exception as e:
    result["error"] = f"{type(e).__name__}: {e}"
    result["trace"] = traceback.format_exc()[-2000:]
json.dump(result, open(f"{W}/result_ppocr_det.json", "w"), indent=1)
print(json.dumps({k: v for k, v in result.items() if k != "trace"}, indent=1))
