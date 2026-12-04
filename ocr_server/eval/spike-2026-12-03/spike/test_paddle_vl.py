"""PaddleOCR-VL 1.6 full pipeline (native Paddle backend) on GPU 0."""
import json, time, traceback, glob, os
W = "/kaggle/working/spike"
pages = json.load(open(f"{W}/pages.json"))
result = {"test": "paddleocr_vl_1.6_native", "ok": False}
try:
    t = time.time()
    from paddleocr import PaddleOCRVL
    import paddle
    pipeline = PaddleOCRVL(pipeline_version="v1.6", device="gpu:0")
    result["load_s"] = round(time.time() - t, 1)
    per_page = []
    for path in pages:
        t = time.time()
        output = pipeline.predict(path)
        out_dir = f"{W}/paddle_vl/{os.path.basename(path)[:-4]}"
        os.makedirs(out_dir, exist_ok=True)
        for res in output:
            res.save_to_json(save_path=out_dir)
            res.save_to_markdown(save_path=out_dir)
        seconds = round(time.time() - t, 1)
        labels = {}
        for f in glob.glob(f"{out_dir}/*.json"):
            data = json.load(open(f))
            for block in data.get("parsing_res_list", []):
                label = block.get("block_label", "?")
                labels[label] = labels.get(label, 0) + 1
        per_page.append({"page": os.path.basename(path), "seconds": seconds, "blocks": labels})
    result["pages"] = per_page
    result["peak_gpu_mb"] = round(paddle.device.cuda.max_memory_allocated() / 2**20)
    result["ok"] = True
except Exception as e:
    result["error"] = f"{type(e).__name__}: {e}"
    result["trace"] = traceback.format_exc()[-2000:]
json.dump(result, open(f"{W}/result_paddle_vl.json", "w"), indent=1)
print(json.dumps({k: v for k, v in result.items() if k != "trace"}, indent=1))
