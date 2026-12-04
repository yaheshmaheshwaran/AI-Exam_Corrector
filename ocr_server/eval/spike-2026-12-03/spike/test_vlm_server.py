"""Starts one model with `vllm serve` on GPU 1 (fp16), reads the test pages with each prompt, stops it.
Usage: test_vlm_server.py <name> <hf_model> <prompt>[||<prompt 2>...]
Prompt variant i is saved as <name>_v<i>_<page>.md."""
import base64, json, os, subprocess, sys, time, traceback, urllib.request
W = "/kaggle/working/spike"
name, model, prompts = sys.argv[1], sys.argv[2], sys.argv[3].split("||")
pages = json.load(open(f"{W}/pages.json"))
result = {"test": name, "model": model, "ok": False}
log = open(f"{W}/{name}_server.log", "w")
env = dict(os.environ, CUDA_VISIBLE_DEVICES="1")
env.pop("PYTHONPATH", None)
server = subprocess.Popen(
    ["/kaggle/working/vllm-env/bin/vllm", "serve", model, "--dtype", "half", "--trust-remote-code",
     "--max-model-len", "8192", "--gpu-memory-utilization", "0.85", "--port", "8001",
     "--served-model-name", name],
    stdout=log, stderr=subprocess.STDOUT, env=env)
try:
    t = time.time()
    while True:
        if server.poll() is not None:
            raise RuntimeError("server exited; see " + f"{W}/{name}_server.log")
        try:
            urllib.request.urlopen("http://127.0.0.1:8001/v1/models", timeout=5)
            break
        except Exception:
            if time.time() - t > 1500:
                raise RuntimeError("server did not start in 25 min")
            time.sleep(10)
    result["load_s"] = round(time.time() - t, 1)
    from openai import OpenAI
    client = OpenAI(base_url="http://127.0.0.1:8001/v1", api_key="x")
    per_page = []
    for variant, prompt in enumerate(prompts, start=1):
        for path in pages:
            b64 = base64.b64encode(open(path, "rb").read()).decode()
            t = time.time()
            reply = client.chat.completions.create(
                model=name, temperature=0, max_tokens=4096,
                messages=[{"role": "user", "content": [
                    {"type": "image_url", "image_url": {"url": f"data:image/jpeg;base64,{b64}"}},
                    {"type": "text", "text": prompt}]}])
            text = reply.choices[0].message.content or ""
            open(f"{W}/{name}_v{variant}_{os.path.basename(path)[:-4]}.md", "w").write(text)
            per_page.append({"variant": variant, "page": os.path.basename(path),
                             "seconds": round(time.time() - t, 1), "chars": len(text),
                             "tokens": reply.usage.completion_tokens,
                             "finish": reply.choices[0].finish_reason, "start": text[:200]})
    result["pages"] = per_page
    result["ok"] = True
except Exception as e:
    result["error"] = f"{type(e).__name__}: {e}"
    result["trace"] = traceback.format_exc()[-2000:]
    result["server_log_tail"] = open(f"{W}/{name}_server.log").read()[-2500:]
finally:
    server.terminate()
    try:
        server.wait(60)
    except Exception:
        server.kill()
json.dump(result, open(f"{W}/result_{name}.json", "w"), indent=1)
print(json.dumps({k: v for k, v in result.items() if k not in ("trace",)}, indent=1)[:4000])
