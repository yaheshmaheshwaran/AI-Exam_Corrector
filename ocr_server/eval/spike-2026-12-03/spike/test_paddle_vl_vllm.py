"""Serves PaddleOCR-VL-1.6 with vLLM (fp16, GPU 0) and runs the Paddle pipeline against it."""
import json, os, subprocess, time, traceback, urllib.request
W = "/kaggle/working/spike"
pages = json.load(open(f"{W}/pages.json"))
result = {"test": "paddleocr_vl_1.6_vllm", "ok": False}
log = open(f"{W}/paddle_vllm_server.log", "w")
env = dict(os.environ, CUDA_VISIBLE_DEVICES="0")
env.pop("PYTHONPATH", None)
server = subprocess.Popen(
    ["/kaggle/working/vllm-env/bin/vllm", "serve", "PaddlePaddle/PaddleOCR-VL-1.6", "--trust-remote-code",
     "--dtype", "half", "--max-num-batched-tokens", "16384", "--no-enable-prefix-caching",
     "--trust-request-mm-kwargs",
     "--gpu-memory-utilization", "0.5", "--port", "8002", "--served-model-name", "PaddleOCR-VL-1.6-0.9B"],
    stdout=log, stderr=subprocess.STDOUT, env=env)
try:
    t = time.time()
    while True:
        if server.poll() is not None:
            raise RuntimeError("vLLM server exited; see paddle_vllm_server.log")
        try:
            urllib.request.urlopen("http://127.0.0.1:8002/v1/models", timeout=5)
            break
        except Exception:
            if time.time() - t > 1500:
                raise RuntimeError("server did not start in 25 min")
            time.sleep(10)
    result["server_start_s"] = round(time.time() - t, 1)
    from paddleocr import PaddleOCRVL
    pipeline = PaddleOCRVL(pipeline_version="v1.6", device="gpu:0", vl_rec_backend="vllm-server",
                           vl_rec_server_url="http://127.0.0.1:8002/v1",
                           vl_rec_api_model_name="PaddleOCR-VL-1.6-0.9B")
    per_page = []
    for path in pages:
        t = time.time()
        out_dir = f"{W}/paddle_vl_vllm/{os.path.basename(path)[:-4]}"
        os.makedirs(out_dir, exist_ok=True)
        for res in pipeline.predict(path):
            res.save_to_markdown(save_path=out_dir)
        per_page.append({"page": os.path.basename(path), "seconds": round(time.time() - t, 1)})
    result["pages"] = per_page
    result["ok"] = True
except Exception as e:
    result["error"] = f"{type(e).__name__}: {e}"
    result["trace"] = traceback.format_exc()[-2000:]
    result["server_log_tail"] = open(f"{W}/paddle_vllm_server.log").read()[-2500:]
finally:
    server.terminate()
    try:
        server.wait(60)
    except Exception:
        server.kill()
json.dump(result, open(f"{W}/result_paddle_vl_vllm.json", "w"), indent=1)
print(json.dumps({k: v for k, v in result.items() if k != "trace"}, indent=1)[:4000])
