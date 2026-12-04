"""Builds the two Kaggle notebooks from the server code in this folder.

    python3 ocr_server/kaggle/make_notebooks.py

- marklume_ocr_cache.ipynb: run ONCE as a saved version ("Save Version" -> "Save & Run All").
  Installs everything and saves it, with the small models, as the notebook's output.
- marklume_ocr_server.ipynb: run every time. Unpacks that output (about 5-8 min instead of
  30-40), starts the models and prints the address to paste into Marklume.

The server's .py files are written into the server notebook, so nothing else has to be uploaded.
Run this again after changing any server file.
"""
import json
import os

HERE = os.path.dirname(os.path.abspath(__file__))
SERVER = os.path.dirname(HERE)
FILES = ["config.py", "app.py", "services.py", "launcher.py", "paddle_service.py",
         "pipeline/__init__.py", "pipeline/align.py", "pipeline/clients.py", "pipeline/combine.py",
         "pipeline/handwriting.py", "pipeline/ink.py", "pipeline/loops.py", "pipeline/markdown.py",
         "pipeline/rows.py", "pipeline/spelling.py", "pipeline/strike.py"]
CODE_DIR = "/root/marklume/server"


def md(cells, text):
    cells.append({"cell_type": "markdown", "metadata": {}, "source": text.strip("\n").splitlines(True)})


def code(cells, text):
    cells.append({"cell_type": "code", "metadata": {}, "execution_count": None, "outputs": [],
                  "source": text.strip("\n").splitlines(True)})


def save(cells, name):
    nb = {"cells": cells, "nbformat": 4, "nbformat_minor": 5,
          "metadata": {"kernelspec": {"display_name": "Python 3", "language": "python", "name": "python3"},
                       "language_info": {"name": "python"},
                       "kaggle": {"accelerator": "nvidiaTeslaT4", "isInternetEnabled": True}}}
    json.dump(nb, open(os.path.join(HERE, name), "w"), indent=1)
    print("wrote", name, len(cells), "cells")


CHECKS = r'''
import glob, json, os, shutil, socket, subprocess, sys, time
ROOT = "/root/marklume"
os.makedirs(ROOT, exist_ok=True)
try:
    socket.create_connection(("pypi.org", 443), timeout=10).close()
except OSError:
    raise SystemExit("NO INTERNET: Session options -> Internet: On, then Run all again.")
gpus = subprocess.run(["nvidia-smi", "--query-gpu=index,name,memory.total", "--format=csv,noheader"],
                      capture_output=True, text=True).stdout.strip()
print(gpus)
if gpus.count("T4") < 2:
    raise SystemExit("Needs Accelerator: GPU T4 x2 (Session options -> Accelerator).")
'''

# Full install, shared by both notebooks (the server notebook uses it only when no cache is attached).
INSTALL = r'''
def sh(cmd):
    print("$", cmd, flush=True)
    done = subprocess.run(cmd, shell=True, text=True, capture_output=True)
    if done.returncode:
        print(done.stdout[-3000:], done.stderr[-3000:])
        raise SystemExit(f"failed: {cmd}")

def install_everything():
    t = time.time()
    sh("pip -q install uv")
    os.environ["UV_PYTHON_INSTALL_DIR"] = f"{ROOT}/python"       # inside ROOT, so the cache carries it
    clean = "env -u PYTHONPATH UV_PYTHON_INSTALL_DIR=" + f"{ROOT}/python"
    sh(f"{clean} uv venv {ROOT}/paddle-env --python 3.12 --seed -q")
    sh(f"{clean} uv venv {ROOT}/vllm-env --python 3.12 --seed -q")
    sh(f"{clean} uv pip install -q --python {ROOT}/paddle-env/bin/python 'paddlepaddle-gpu==3.2.1' "
       "--index-url https://www.paddlepaddle.org.cn/packages/stable/cu126/ --extra-index-url https://pypi.org/simple "
       "--index-strategy unsafe-best-match")
    sh(f"{clean} uv pip install -q --python {ROOT}/paddle-env/bin/python 'paddleocr[doc-parser]>=3.6.0'")
    sh(f"{clean} uv pip install -q --python {ROOT}/vllm-env/bin/python vllm")
    os.makedirs(f"{ROOT}/bin", exist_ok=True)
    sh(f"curl -sL -o {ROOT}/bin/cloudflared https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64 && chmod +x {ROOT}/bin/cloudflared")
    print(f"installed in {time.time() - t:.0f} s")
'''

ENV = r'''
# Model files live inside ROOT so the cache can carry them; Nanonets (7.5 GB) is downloaded at start.
os.environ["HF_HOME"] = f"{ROOT}/hf"
os.environ["UV_PYTHON_INSTALL_DIR"] = f"{ROOT}/python"
'''


def cache_notebook():
    cells = []
    md(cells, r"""
# Marklume OCR server — build the fast-start cache (run once)

This installs the OCR server's tools and downloads the small models, then saves them as this
notebook's output. The server notebook then starts in about 5–8 minutes instead of 30–40.

**How to run it (once):**
1. Accelerator **GPU T4 ×2**, Internet **on**.
2. Top right: **Save Version** → **Save & Run All (Commit)** → Save. It runs by itself (about 40–60 min).
   You can close the tab.
3. When the version has finished, the output (`marklume-cache/`) is ready. In the server notebook:
   **Add Input** → **Your Work** → **Notebooks** → this notebook.

Run it again only when the server's packages change (I will tell you).
""")
    code(cells, CHECKS + ENV)
    code(cells, INSTALL + "\ninstall_everything()")
    code(cells, r'''
# Download the small models now so they are inside the cache. Nanonets is too big for the 20 GB
# output limit together with the tools; the server downloads it at start (1-3 min on Kaggle).
clean = {k: v for k, v in os.environ.items() if k != "PYTHONPATH"}
# Weights in one format only (some repos carry both .bin and .safetensors).
dl = ("from huggingface_hub import snapshot_download as d; "
      "[d(m, ignore_patterns=['*.bin', '*.h5', '*.msgpack', '*.onnx', '*.ot']) for m in "
      "('PaddlePaddle/PaddleOCR-VL-1.6', 'zai-org/GLM-OCR', 'microsoft/trocr-large-handwritten')]")
subprocess.run([f"{ROOT}/vllm-env/bin/python", "-c", dl], env=clean, check=True)
# Paddle's own layout and line models download on first use; use them once on a blank page.
from PIL import Image
Image.new("RGB", (800, 600), "white").save(f"{ROOT}/blank.jpg")
warm = ("from paddleocr import TextDetection, LayoutDetection; "
        "TextDetection(model_name='PP-OCRv5_server_det', device='gpu:0').predict('" + ROOT + "/blank.jpg'); "
        "LayoutDetection(model_name='PP-DocLayoutV3', device='gpu:0').predict('" + ROOT + "/blank.jpg')")
done = subprocess.run([f"{ROOT}/paddle-env/bin/python", "-c", warm], env=clean, capture_output=True, text=True)
print(done.stdout[-1500:], done.stderr[-1500:])
print(subprocess.run(f"du -sh {ROOT}/* ~/.paddlex 2>/dev/null", shell=True, capture_output=True, text=True).stdout)
''')
    code(cells, r'''
# Pack. gzip -1 is fast and still halves the CUDA libraries; each part stays well under Kaggle's limits.
OUT = "/kaggle/working/marklume-cache"
os.makedirs(OUT, exist_ok=True)
gz = "pigz -1" if shutil.which("pigz") else "gzip -1"
parts = {"envs": [f"{ROOT}/paddle-env", f"{ROOT}/vllm-env", f"{ROOT}/python", f"{ROOT}/bin"],
         "models": [f"{ROOT}/hf", "/root/.paddlex"]}
for name, paths in parts.items():
    paths = " ".join(p for p in paths if os.path.exists(p))
    t = time.time()
    subprocess.run(f"tar -I '{gz}' -cf {OUT}/{name}.tar.gz -P {paths}", shell=True, check=True)
    print(name, f"{os.path.getsize(f'{OUT}/{name}.tar.gz') / 2**30:.1f} GB in {time.time() - t:.0f} s")
json.dump({"built": time.strftime("%Y-%m-%d %H:%M"), "parts": list(parts)}, open(f"{OUT}/manifest.json", "w"))
print(subprocess.run(f"du -sh {OUT}", shell=True, capture_output=True, text=True).stdout)
''')
    save(cells, "marklume_ocr_cache.ipynb")


def server_notebook():
    cells = []
    md(cells, r"""
# Marklume OCR server — start

**Every time:** Accelerator **GPU T4 ×2**, Internet **on** → **Run all**. When the last cell prints
**PASTE THIS INTO MARKLUME**, copy that address into Marklume → Settings → OCR server address.
Keep this tab open while scanning; the last cell keeps running on purpose.

**Fast start:** attach the cache once (**Add Input** → **Your Work** → **Notebooks** →
*marklume_ocr_cache*). Without it, the first cell installs everything (30–40 min).
""")
    code(cells, CHECKS + ENV)
    code(cells, INSTALL + r'''
manifest = glob.glob("/kaggle/input/**/marklume-cache/manifest.json", recursive=True)
t = time.time()
if os.path.exists(f"{ROOT}/.ready"):
    # Already set up in this session (the models may be running from these files): never unpack over them.
    print("Already set up in this session.")
elif manifest:
    cache = os.path.dirname(manifest[0])
    gz = "pigz -dc" if shutil.which("pigz") else "gzip -dc"
    for part in json.load(open(manifest[0]))["parts"]:
        sh(f"{gz} {cache}/{part}.tar.gz | tar -xf - -P")
    sh("pip -q install uv")
    print(f"cache unpacked in {time.time() - t:.0f} s (built {json.load(open(manifest[0]))['built']})")
else:
    print("No cache attached: installing everything (30-40 min).")
    install_everything()
sh("pip -q install fastapi uvicorn rapidfuzz")
open(f"{ROOT}/.ready", "w").write("ok")
check = subprocess.run([sys.executable, "-c", "import torch, transformers, cv2; print(torch.__version__)"],
                       capture_output=True, text=True)
if check.returncode:
    raise SystemExit("System PyTorch is broken: Run -> Factory reset, then Run all.\n" + check.stderr[-800:])
''')
    files = []
    for rel in FILES:
        src = open(os.path.join(SERVER, rel)).read()
        files.append((rel, src))
    code(cells, "# The server code (generated from ocr_server/ in the Marklume repo; do not edit here).\n"
         "FILES = " + json.dumps(dict(files), indent=0) + "\n"
         f"for rel, src in FILES.items():\n"
         f"    path = '{CODE_DIR}/' + rel\n"
         "    os.makedirs(os.path.dirname(path), exist_ok=True)\n"
         "    open(path, 'w').write(src)\n"
         "print(len(FILES), 'server files written')")
    code(cells, f'''
# Starts every model, then prints the address. This cell keeps running: stop it to stop the server.
os.environ["MARKLUME_ROOT"] = ROOT
!cd {CODE_DIR} && python -u launcher.py
''')
    save(cells, "marklume_ocr_server.ipynb")


if __name__ == "__main__":
    cache_notebook()
    server_notebook()
