"""Sends every page JPEG in a folder to the OCR server and saves each page result.

    python3 scan_script.py <address> <pages folder> <out folder> [--parallel 4]

<address> is the one the Kaggle notebook prints (https://.../k/<key>). Pages are sent at the same
time, up to --parallel (the server reads 4 at once). A page that fails is retried twice.
"""
import argparse
import base64
import json
import os
import sys
import time
import urllib.request
from concurrent.futures import ThreadPoolExecutor


def scan(address, path, out_dir, tries=3):
    name = os.path.splitext(os.path.basename(path))[0]
    body = json.dumps({"image": base64.b64encode(open(path, "rb").read()).decode()}).encode()
    for attempt in range(1, tries + 1):
        t = time.time()
        try:
            req = urllib.request.Request(f"{address}/scan/handwritten-page", data=body,
                                         headers={"Content-Type": "application/json"})
            result = json.load(urllib.request.urlopen(req, timeout=600))
            json.dump(result, open(os.path.join(out_dir, f"{name}.json"), "w"), indent=1, ensure_ascii=False)
            open(os.path.join(out_dir, f"{name}.md"), "w").write(result.get("markdown", ""))
            return name, time.time() - t, None
        except Exception as e:  # noqa: BLE001 — report and retry
            err = f"{type(e).__name__}: {getattr(e, 'read', lambda: b'')()[:300] or e}"
            print(f"  {name} attempt {attempt} failed after {time.time() - t:.0f} s: {err}", flush=True)
            time.sleep(5)
    return name, None, err


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("address")
    ap.add_argument("pages")
    ap.add_argument("out")
    ap.add_argument("--parallel", type=int, default=4)
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    pages = sorted(os.path.join(a.pages, f) for f in os.listdir(a.pages) if f.lower().endswith((".jpg", ".jpeg")))
    start = time.time()
    with ThreadPoolExecutor(a.parallel) as pool:
        results = list(pool.map(lambda p: scan(a.address.rstrip("/"), p, a.out), pages))
    for name, secs, err in results:
        print(f"{name}: {'%.0f s' % secs if secs else 'FAILED ' + err}")
    total = time.time() - start
    print(f"{len(pages)} pages in {total:.0f} s ({total / len(pages):.1f} s per page)")
    json.dump({"pages": len(pages), "seconds": round(total), "results": results},
              open(os.path.join(a.out, "run.json"), "w"), indent=1)
    sys.exit(1 if any(err for _, _, err in results) else 0)


if __name__ == "__main__":
    main()
