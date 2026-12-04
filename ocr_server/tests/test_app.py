"""HTTP surface without models: the key prefix guards every route."""
import os

os.environ["MARKLUME_FAKE_MODELS"] = "1"
os.environ["MARKLUME_KEY"] = "test-key"

from fastapi.testclient import TestClient  # noqa: E402

import app as server  # noqa: E402

client = TestClient(server.asgi)


def test_routes_need_the_key():
    assert client.get("/health").status_code == 404
    assert client.get("/k/wrong/health").status_code == 404


def test_health_with_key():
    reply = client.get("/k/test-key/health")
    assert reply.status_code == 200
    body = reply.json()
    assert body["schema"] == "scan:v1" and body["ok"] is False


def test_bad_image_and_no_models():
    assert client.post("/k/test-key/scan/handwritten-page", json={"image": "bm90IGFuIGltYWdl"}).status_code == 503


def _wait(job_id, limit=5.0):
    import time
    start = time.time()
    while time.time() - start < limit:
        body = client.get(f"/k/test-key/jobs/{job_id}").json()
        if body["state"] in ("done", "failed"):
            return body
        time.sleep(0.05)
    raise AssertionError("job did not finish")


def test_job_reports_failure_instead_of_hanging():
    job = client.post("/k/test-key/jobs", json={"kind": "handwritten", "image": "bm90IGFuIGltYWdl"}).json()
    body = _wait(job["id"])
    assert body["state"] == "failed" and body["status"] == 503


def test_unknown_job_and_bad_kind():
    assert client.get("/k/test-key/jobs/nope").status_code == 404
    assert client.post("/k/test-key/jobs", json={"kind": "poem", "image": "x"}).status_code == 422 or \
        client.post("/k/test-key/jobs", json={"kind": "poem", "image": "x"}).status_code == 400


def test_replay_returns_the_most_similar_saved_page(tmp_path, monkeypatch):
    import base64
    import json

    import cv2
    import numpy as np
    (tmp_path / "pages").mkdir()
    (tmp_path / "result").mkdir()
    for name, value in (("page-01", 40), ("page-02", 220)):
        img = np.full((400, 300, 3), 255, np.uint8)
        cv2.rectangle(img, (20, 20), (280, 200 if value == 40 else 380), (value, value, value), -1)
        cv2.imwrite(str(tmp_path / "pages" / f"{name}.jpg"), img)
        json.dump({"schema": "scan:v1", "lines": [{"text": name}], "warnings": []},
                  open(tmp_path / "result" / f"{name}.json", "w"))
    monkeypatch.setattr(server, "REPLAY", str(tmp_path))
    monkeypatch.setattr(server, "_REPLAY_SET", [])
    page = cv2.imread(str(tmp_path / "pages" / "page-01.jpg"))
    page = cv2.resize(page, (450, 600))                      # re-rendered at another size
    image = base64.b64encode(cv2.imencode(".jpg", page)[1].tobytes()).decode()
    job = client.post("/k/test-key/jobs", json={"kind": "handwritten", "image": image}).json()
    body = _wait(job["id"])
    assert body["state"] == "done" and body["result"]["lines"][0]["text"] == "page-01"
    assert client.get("/k/test-key/health").json()["ok"] is True
