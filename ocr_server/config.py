"""Settings shared by the OCR server and the Kaggle notebooks. Paths match the Kaggle layout."""
import os

SCHEMA = "scan:v1"
SERVER_VERSION = "1.0.0"

# Where the environments, caches and per-request files live (same paths on every Kaggle session,
# so the saved cache can be unpacked straight back into place).
ROOT = os.environ.get("MARKLUME_ROOT", "/root/marklume")
PADDLE_PY = f"{ROOT}/paddle-env/bin/python"
VLLM_BIN = f"{ROOT}/vllm-env/bin/vllm"
JOBS = os.environ.get("MARKLUME_JOBS", f"{ROOT}/jobs")

# Models. Roles were agreed after the Phase 0 scores (see ocr_server/README.md).
NANONETS = "nanonets/Nanonets-OCR2-3B"
GLM_OCR = "zai-org/GLM-OCR"
PADDLE_VL = "PaddlePaddle/PaddleOCR-VL-1.6"
PADDLE_VL_NAME = "PaddleOCR-VL-1.6-0.9B"
LINE_DETECTOR = "PP-OCRv5_server_det"
TROCR = "microsoft/trocr-large-handwritten"

# Local ports.
PADDLE_VL_PORT = 8010      # vLLM, GPU 0
NANONETS_PORT = 8011       # vLLM, GPU 1
GLM_PORT = 8012            # vLLM, GPU 0, started only when needed
PADDLE_SERVICE_PORT = 8020 # paddle-env: layout + line boxes
APP_PORT = 8000            # this server (behind the cloudflared tunnel)

# GPU memory shares proven in Phase 0b (T4 x2): Nanonets needs GPU 1 alone.
PADDLE_VL_UTIL = 0.5
NANONETS_UTIL = 0.88
GLM_UTIL = 0.3

# The verbatim prompt: the student's own spelling must survive, because misspellings cost marks.
HANDWRITTEN_PROMPT = (
    "Extract the text from the above document exactly as written, as if you were reading it naturally. "
    "This is a student's handwritten exam answer: copy every word letter by letter, keep every spelling "
    "mistake, grammar mistake and abbreviation exactly as written, and never correct, complete or improve "
    "anything. Mark struck-through words with ~~ ~~. Return the tables in html format. Return the equations "
    "in LaTeX representation.")
TYPED_PROMPT = (
    "Extract the text from the above document as if you were reading it naturally. "
    "Return the tables in html format. Return the equations in LaTeX representation.")
GLM_PROMPT = "Text Recognition:"

# Limits.
MAX_TOKENS = 4096
READER_TIMEOUT_S = 300
PADDLE_TIMEOUT_S = 180
