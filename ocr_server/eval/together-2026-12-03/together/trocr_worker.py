"""System environment: TrOCR Large reads each page's lines as soon as they exist."""
import json, os, time, torch
from PIL import Image
from transformers import TrOCRProcessor, VisionEncoderDecoderModel
W = "/kaggle/working/together"
pages = json.load(open(f"{W}/pages.json"))
t = time.time()
processor = TrOCRProcessor.from_pretrained("microsoft/trocr-large-handwritten")
model = VisionEncoderDecoderModel.from_pretrained("microsoft/trocr-large-handwritten",
                                                  torch_dtype=torch.float16).to("cuda:0").eval()
warm = processor(images=[Image.new("RGB", (384, 64), "white")], return_tensors="pt").pixel_values
model.generate(warm.to("cuda:0", torch.float16), max_new_tokens=4)          # warm-up
print(json.dumps({"trocr_load_s": round(time.time() - t, 1)}), flush=True)
for path in pages:
    name = os.path.basename(path)[:-4]
    while not os.path.exists(f"{W}/{name}_lines.json"):
        time.sleep(0.2)
    page = Image.open(path).convert("RGB")
    crops = [page.crop(tuple(b)) for b in json.load(open(f"{W}/{name}_lines.json"))]
    t = time.time()
    texts = []
    for i in range(0, len(crops), 48):
        pixels = processor(images=crops[i:i + 48], return_tensors="pt").pixel_values.to("cuda:0", torch.float16)
        with torch.no_grad():
            out = model.generate(pixels, max_new_tokens=64)
        texts += processor.batch_decode(out, skip_special_tokens=True)
    open(f"{W}/trocr_{name}.txt", "w").write("\n".join(texts))
    print(json.dumps({"page": name, "trocr_s": round(time.time() - t, 2), "lines": len(crops)}), flush=True)
print(json.dumps({"trocr_peak_mb": round(torch.cuda.max_memory_allocated("cuda:0") / 2**20)}), flush=True)
