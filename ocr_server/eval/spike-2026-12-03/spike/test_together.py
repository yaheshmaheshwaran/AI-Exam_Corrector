"""All models resident at once, as the real server will run them."""
import json, os, subprocess, threading, time, traceback, urllib.request
W = "/kaggle/working/spike"
result = {"test": "all_models_together", "ok": False}
peak = {"0": 0, "1": 0}
stop = threading.Event()

def sample():
    while not stop.is_set():
        out = subprocess.run(["nvidia-smi", "--query-gpu=index,memory.used", "--format=csv,noheader,nounits"],
                             capture_output=True, text=True).stdout
        for line in out.strip().splitlines():
            index, used = [x.strip() for x in line.split(",")]
            peak[index] = max(peak[index], int(used))
        time.sleep(1)

clean = dict(os.environ); clean.pop("PYTHONPATH", None)
log = open(f"{W}/together_server.log", "w")
server = subprocess.Popen(
    ["/kaggle/working/vllm-env/bin/vllm", "serve", "nanonets/Nanonets-OCR2-3B", "--dtype", "half",
     "--trust-remote-code", "--max-model-len", "8192", "--gpu-memory-utilization", "0.5",
     "--port", "8003", "--served-model-name", "nanonets"],
    stdout=log, stderr=subprocess.STDOUT, env=dict(clean, CUDA_VISIBLE_DEVICES="1"))
sampler = threading.Thread(target=sample, daemon=True); sampler.start()
try:
    t = time.time()
    while True:
        if server.poll() is not None:
            raise RuntimeError("vLLM server exited; see together_server.log")
        try:
            urllib.request.urlopen("http://127.0.0.1:8003/v1/models", timeout=5); break
        except Exception:
            if time.time() - t > 1500:
                raise RuntimeError("server did not start in 25 min")
            time.sleep(10)
    t = time.time()
    paddle = subprocess.Popen(["/kaggle/working/paddle-env/bin/python", f"{W}/test_paddle_vl.py"], env=clean,
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    trocr = subprocess.Popen(["python", f"{W}/test_trocr.py"], stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT, text=True)
    from openai import OpenAI
    import base64
    client = OpenAI(base_url="http://127.0.0.1:8003/v1", api_key="x")
    page = json.load(open(f"{W}/pages.json"))[0]
    b64 = base64.b64encode(open(page, "rb").read()).decode()
    client.chat.completions.create(model="nanonets", temperature=0, max_tokens=2048, messages=[{
        "role": "user", "content": [{"type": "image_url", "image_url": {"url": f"data:image/jpeg;base64,{b64}"}},
                                    {"type": "text", "text": "Extract the text from the above document."}]}])
    paddle_out, _ = paddle.communicate(timeout=1800)
    trocr_out, _ = trocr.communicate(timeout=1800)
    result["wall_s"] = round(time.time() - t, 1)
    result["paddle_ok"] = '"ok": true' in paddle_out
    result["trocr_ok"] = '"ok": true' in trocr_out
    result["ok"] = result["paddle_ok"] and result["trocr_ok"]
    if not result["ok"]:
        result["error"] = (paddle_out[-800:] if not result["paddle_ok"] else "") + (trocr_out[-800:] if not result["trocr_ok"] else "")
except Exception as e:
    result["error"] = f"{type(e).__name__}: {e}"
    result["trace"] = traceback.format_exc()[-2000:]
finally:
    stop.set(); server.terminate()
    try:
        server.wait(60)
    except Exception:
        server.kill()
result["peak_gpu_mb"] = peak
json.dump(result, open(f"{W}/result_together.json", "w"), indent=1)
print(json.dumps({k: v for k, v in result.items() if k != "trace"}, indent=1))
