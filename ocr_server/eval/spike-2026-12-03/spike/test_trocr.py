"""Reads the PP-OCRv5 line crops with TrOCR Large; records speed and token confidence."""
import json, time, traceback, os
W = "/kaggle/working/spike"
pages = json.load(open(f"{W}/pages.json"))
result = {"test": "trocr_large_handwritten", "ok": False}
try:
    import torch
    from PIL import Image
    from transformers import TrOCRProcessor, VisionEncoderDecoderModel
    t = time.time()
    name = "microsoft/trocr-large-handwritten"
    processor = TrOCRProcessor.from_pretrained(name)
    model = VisionEncoderDecoderModel.from_pretrained(name, torch_dtype=torch.float16).to("cuda:1").eval()
    result["load_s"] = round(time.time() - t, 1)
    per_page, samples = [], []
    for path in pages:
        boxes_file = path[:-4] + "_lines.json"
        if not os.path.exists(boxes_file):
            raise RuntimeError("run the PP-OCRv5 test first: no line boxes")
        page = Image.open(path).convert("RGB")
        crops = [page.crop(tuple(b)) for b in json.load(open(boxes_file))]
        t = time.time()
        texts, confs = [], []
        for i in range(0, len(crops), 32):
            batch = crops[i:i + 32]
            pixels = processor(images=batch, return_tensors="pt").pixel_values.to("cuda:1", torch.float16)
            with torch.no_grad():
                out = model.generate(pixels, max_new_tokens=64, output_scores=True, return_dict_in_generate=True)
            scores = model.compute_transition_scores(out.sequences, out.scores, normalize_logits=True)
            texts += processor.batch_decode(out.sequences, skip_special_tokens=True)
            for row in scores:
                probs = row.float().exp()
                probs = probs[probs > 0]
                confs.append(round(float(probs.mean()) if len(probs) else 0.0, 3))
        seconds = round(time.time() - t, 2)
        with open(f"{W}/trocr_{os.path.basename(path)[:-4]}.txt", "w") as out_file:
            for line, conf in zip(texts, confs):
                out_file.write(f"{conf:.3f}\t{line}\n")
        per_page.append({"page": os.path.basename(path), "lines": len(crops), "seconds": seconds,
                         "mean_conf": round(sum(confs) / max(1, len(confs)), 3)})
        samples += [{"text": x, "conf": c} for x, c in list(zip(texts, confs))[:8]]
    result["pages"] = per_page
    result["samples"] = samples[:16]
    result["peak_gpu_mb"] = round(torch.cuda.max_memory_allocated("cuda:1") / 2**20)
    result["ok"] = True
except Exception as e:
    result["error"] = f"{type(e).__name__}: {e}"
    result["trace"] = traceback.format_exc()[-2000:]
json.dump(result, open(f"{W}/result_trocr.json", "w"), indent=1)
print(json.dumps({k: v for k, v in result.items() if k != "trace"}, indent=1))
