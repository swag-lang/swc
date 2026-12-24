# PDF rendering and saving on the CPU

| Item | Value |
|---|---|
| `swc` | 0.1.1201-dev, built from commit 7c5ddce655 |
| Date | 2026-12-24 |
| Host | Intel Xeon at 2.1 GHz, 4 virtual cores, 15 GB, Linux x86-64, a shared virtual machine |
| PDFium | 161.0.8216.0@sourcebuild-toolchained, pypdfium2 5.16.0 |
| Run | one worker on one core, side 1200, 3 batches of 2 samples |

195 pages of the corpus; 194 rendered by both engines with the same dimensions. Times are medians of CPU time.

| Phase | Swag / PDFium, geometric mean | Sum Swag ms | Sum PDFium ms |
|---|---:|---:|---:|
| open | 1.86 | 55 | 30 |
| load | 1.26 | 770 | 373 |
| render | 1.60 | 6268 | 3972 |
| total | 1.56 | 7094 | 4378 |

Swag is faster in total on 77 pages. The slowest pages against PDFium:

| Page | Swag ms | PDFium ms |
|---|---:|---:|
| bitmap-mmr.pdf p1 | 159.0 | 3.3 |
| bitmap-stripe-single.pdf p1 | 143.9 | 3.4 |
| bitmap-template2.pdf p1 | 144.3 | 3.5 |
| bitmap-template1.pdf p1 | 144.0 | 3.6 |
| bitmap-symbol.pdf p1 | 145.8 | 3.6 |

Not compared: pdfjs-jpx_numcomps.pdf p1.
The sampled presence of ink differs on: issue_cmap12.pdf p1, function_based_shading_cmyk.pdf p1, function_based_shading_cmyk.pdf p2, pdfium-text-form-multiple.pdf p1.

## Full save of pdfbox-jpeg.pdf

| Engine | Save ms | Output bytes |
|---|---:|---:|
| swag | 0.025 | 41127 |
| pdfium | 0.055 | 41187 |
