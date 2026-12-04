"""TrOCR Large re-reads each line box letter by letter: the spelling cross-check.

Runs in the main server process (PyTorch, GPU 0). Paddle must never be imported here: the two
libraries break each other's CUDA libraries when they share a process.
"""
import threading

import config


class SpellingReader:
    def __init__(self, device="cuda:0", batch=48):
        import torch
        from PIL import Image
        from transformers import TrOCRProcessor, VisionEncoderDecoderModel
        self.torch, self.Image, self.device, self.batch = torch, Image, device, batch
        self.processor = TrOCRProcessor.from_pretrained(config.TROCR)
        self.model = VisionEncoderDecoderModel.from_pretrained(config.TROCR, torch_dtype=torch.float16).to(device).eval()
        self.lock = threading.Lock()
        self.read([Image.new("RGB", (384, 64), "white")])          # warm-up

    def read(self, crops):
        """TrOCR text for each crop (PIL images), same order."""
        texts = []
        with self.lock, self.torch.no_grad():
            for i in range(0, len(crops), self.batch):
                pixels = self.processor(images=crops[i:i + self.batch], return_tensors="pt").pixel_values
                out = self.model.generate(pixels.to(self.device, self.torch.float16), max_new_tokens=64)
                texts += self.processor.batch_decode(out, skip_special_tokens=True)
        return texts

    def read_boxes(self, page, boxes):
        return self.read([page.crop(tuple(b)) for b in boxes]) if boxes else []
