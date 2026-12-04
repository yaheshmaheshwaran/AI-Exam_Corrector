# OCR scores against the hand-checked pages

## TrOCR Large (+PP-OCRv5 lines)

| page | char acc | word recall | word precision | spelling kept | labels found | crossed-out |
|---|---|---|---|---|---|---|
| 001 | 58.9% | 80.6% | 54.0% | Arudino ✓ | 2/2 | — |
| 002 | 90.4% | 92.9% | 94.0% | Defenition ✓ | 1/2 | not marked (struck word left out) |
| 003 | 91.7% | 89.6% | 88.0% | curtain ✗, exceded ✗ | 1/1 | not marked (struck word left out) |

## PaddleOCR-VL 1.6 native

| page | char acc | word recall | word precision | spelling kept | labels found | crossed-out |
|---|---|---|---|---|---|---|
| 001 | 96.6% | 94.0% | 92.6% | Arudino ✗ | 2/2 | — |
| 002 | 95.7% | 91.7% | 96.2% | Defenition ✗ | 0/2 | not marked (struck word left out) |
| 003 | 95.5% | 93.0% | 93.0% | curtain ✗, exceded ✗ | 0/1 | not marked (struck word left out) |

## PaddleOCR-VL 1.6 vLLM

| page | char acc | word recall | word precision | spelling kept | labels found | crossed-out |
|---|---|---|---|---|---|---|
| 001 | 96.6% | 94.0% | 92.6% | Arudino ✗ | 2/2 | — |
| 002 | 95.7% | 91.7% | 96.2% | Defenition ✗ | 0/2 | not marked (struck word left out) |
| 003 | 95.8% | 93.0% | 93.0% | curtain ✗, exceded ✗ | 0/1 | not marked (struck word left out) |

## GLM-OCR

| page | char acc | word recall | word precision | spelling kept | labels found | crossed-out |
|---|---|---|---|---|---|---|
| 001 | 97.6% | 94.0% | 92.6% | Arudino ✗ | 2/2 | — |
| 002 | 99.3% | 97.6% | 97.6% | Defenition ✗ | 2/2 | not marked |
| 003 | 99.2% | 97.4% | 97.4% | curtain ✗, exceded ✗ | 1/1 | not marked (struck word left out) |

## Nanonets-OCR2 (card prompt)

| page | char acc | word recall | word precision | spelling kept | labels found | crossed-out |
|---|---|---|---|---|---|---|
| 001 | 94.6% | 95.5% | 94.1% | Arudino ✗ | 2/2 | — |
| 002 | 99.7% | 97.6% | 97.6% | Defenition ✗ | 2/2 | not marked |
| 003 | 99.3% | 97.4% | 97.4% | curtain ✗, exceded ✗ | 1/1 | marked: low |

## Nanonets-OCR2 (verbatim prompt)

| page | char acc | word recall | word precision | spelling kept | labels found | crossed-out |
|---|---|---|---|---|---|---|
| 001 | 98.3% | 95.5% | 94.1% | Arudino ✗ | 2/2 | — |
| 002 | 99.7% | 97.6% | 97.6% | Defenition ✗ | 2/2 | not marked |
| 003 | 99.3% | 97.4% | 97.4% | curtain ✗, exceded ✗ | 1/1 | marked: low |

## Summary (mean of the pages)

| reader | char acc | word recall | word precision | misspellings kept | labels found |
|---|---|---|---|---|---|
| TrOCR Large (+PP-OCRv5 lines) | 80.4% | 87.7% | 78.7% | 2/4 | 4/5 |
| PaddleOCR-VL 1.6 native | 95.9% | 92.9% | 94.0% | 0/4 | 2/5 |
| PaddleOCR-VL 1.6 vLLM | 96.0% | 92.9% | 94.0% | 0/4 | 2/5 |
| GLM-OCR | 98.7% | 96.3% | 95.9% | 0/4 | 5/5 |
| Nanonets-OCR2 (card prompt) | 97.9% | 96.8% | 96.4% | 0/4 | 5/5 |
| Nanonets-OCR2 (verbatim prompt) | 99.1% | 96.8% | 96.4% | 0/4 | 5/5 |
