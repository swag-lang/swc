# `std/neural`

The planned `neural` module runs pretrained neural networks locally, on the CPU, in Swag. It
owns tensors, weight-file readers, compute kernels, an execution plan, tokenizers, and the
model families that Swag applications use: speech recognition, text recognition in pictures, and
image-text embeddings. It never trains a model and links no inference library. Weights come from
published files with permissive licenses, and they stay outside the executables.

The module imports `core` and `pixel` only. Callers decode media themselves and pass borrowed
16 kHz mono `f32` PCM or a `Pixel.Image`. Swag Scope owns indexing, presentation and model
installation ([app.scope.search.md](app.scope.search.md)). Capture can use the same recognizer
through platform.portability.069.

Reference implementations for comparison are [whisper.cpp](https://github.com/ggml-org/whisper.cpp)
and [ggml](https://github.com/ggml-org/ggml) for kernels and quantization,
[OpenAI Whisper](https://github.com/openai/whisper) (MIT code and weights) for speech,
[PaddleOCR](https://github.com/PaddlePaddle/PaddleOCR) (Apache-2.0) for detection and
recognition, and [OpenCLIP](https://github.com/mlfoundations/open_clip) for embeddings.

### std.neural.001 — Create the module and its tensor contract

- Tags: #feature #design #api
- Evidence: no standard module stores n-dimensional numeric data or runs a neural network.
  `Core.Math.Simd` provides the 128-bit and 256-bit vector types on the x86-64-v3 baseline, and
  `Core.Threading.TaskGraph` provides the parallel job graph the kernels need.
- Next: add `std/modules/neural` with `module.swg` (namespace `Neural`, API documentation),
  then a `Neural.Tensor` value with an element type (`f32`, `f16`, `bf16`, `s8` and quantized
  blocks), a shape of up to four dimensions, element strides, and storage that is either owned
  or borrowed from a weight file. Provide contiguous views, reshape, transpose and slicing without
  copies, plus explicit conversion between element types.
- Done when: the module builds and documents itself in the standard workspace, tests cover
  shape and stride arithmetic, overflow and zero-size boundaries, view lifetime and type
  conversion, and no API exposes a partially initialized tensor.
- Related: std.neural.002, std.neural.007

### std.neural.002 — Map safetensors weights without copying them

- Tags: #feature #conformance #security #memory #api
- Evidence: [safetensors](https://github.com/huggingface/safetensors#format) stores an 8-byte
  little-endian header size, a JSON table of names, types, shapes and byte ranges, then raw
  data. Whisper and CLIP checkpoints on Hugging Face are published in this format.
- Next: open a file read-only through a memory map, parse the header with a size limit, and
  validate every type, shape, offset and range before exposing borrowed tensors by name.
- Done when: loading a model costs no copy of its weights, tensors outlive their file only
  through an explicit owner, and truncated, overlapping, misaligned, oversized or malformed
  files fail with a named reason. A fuzz test over the header and ranges finds no crash.
- Related: std.neural.001, std.neural.003

### std.neural.003 — Read GGUF files and their quantized blocks

- Tags: #feature #conformance #security
- Evidence: [GGUF](https://github.com/ggml-org/ggml/blob/master/docs/gguf.md) carries typed
  metadata, tensor descriptors and aligned data, including the 8-bit and 4-bit block formats
  that let whisper.cpp keep a medium-size model under 1 GiB.
- Next: read the GGUF header, metadata and tensor table with the same validation rules as
  std.neural.002, then describe the `Q8_0`, `Q4_0` and `Q4_K` block layouts as tensor element
  types with exact reference dequantization.
- Done when: a published quantized Whisper file loads, each supported block type dequantizes to
  the reference values of ggml bit for bit, and an unknown type or version fails by name.
- Related: std.neural.002, std.neural.005

### std.neural.004 — Multiply `f32` and `f16` matrices at CPU throughput

- Tags: #feature #optim #concurrency #simd
- Evidence: matrix products dominate encoder and decoder time in every target model. The
  baseline guarantees AVX2 and FMA; AVX-512 has no dispatch contract yet.
- Next: write a cache-blocked matrix product with packed panels and an FMA micro-kernel over
  `Math.Simd.F32x8`, split large products across `TaskGraph` workers, and add a reference scalar
  path for tests. Convert `f16` panels while packing.
- Done when: a benchmark under `bench/` reports single-thread and all-core GFLOPS for the
  shapes of Whisper base and an OCR recognizer, the single-thread kernel reaches at least 70% of
  the machine's measured FMA peak on large squares, and results match the scalar path within
  a documented tolerance.
- Related: platform.portability.103, std.compiler.082, language.parallelism.017

### std.neural.005 — Multiply quantized weights without expanding them

- Tags: #feature #optim #memory #simd
- Evidence: expanding `Q4_K` weights to `f32` before a product multiplies memory traffic by
  eight, which removes the benefit of quantization on a memory-bound decoder.
- Next: compute products directly on `Q8_0`, `Q4_0` and `Q4_K` blocks by quantizing the
  activations to 8 bits per block and accumulating integer dot products with 256-bit
  `Math.Simd` multiply-adds, as ggml does.
- Done when: quantized products match dequantize-then-multiply within the tolerance ggml
  documents, and the Whisper decoder step is measurably faster than with `f16` weights on the
  same machine.
- Related: std.neural.003, std.neural.004

### std.neural.006 — Implement the operators of the target models

- Tags: #feature #test #simd
- Evidence: Whisper, PP-OCR and CLIP together need 1D and 2D convolution, layer and RMS
  normalization, GELU, ReLU and hard-swish, softmax, scaled dot-product attention with a key-value
  cache, embeddings, positional encodings, pooling, upsampling and elementwise arithmetic.
- Next: implement each operator over `Neural.Tensor` with a vectorized path and a scalar
  reference, choosing numerically stable forms for softmax and normalization.
- Done when: each operator has table-driven tests against recorded reference outputs, including
  odd sizes, vector tails and extreme inputs, and the set covers every layer of the three
  target families.
- Related: std.neural.004, std.neural.008

### std.neural.007 — Plan model execution with bounded memory

- Tags: #feature #optim #memory #concurrency #api
- Evidence: running layers eagerly allocates an activation per operation and keeps peak memory
  far above what a forward pass needs.
- Next: describe a model as a static graph of operators, reuse activation buffers from a single
  arena according to tensor lifetimes, run independent work through `TaskGraph`, and report
  progress per layer. Accept a cancellation request between operators.
- Done when: a plan reports its peak activation memory before it runs, two runs of the same
  input give identical results for a fixed thread count, cancellation returns within one layer,
  and no allocation happens inside a steady-state decoder step.
- Related: std.neural.001, language.parallelism.009

### std.neural.008 — Validate models against recorded reference activations

- Tags: #test #conformance
- Evidence: a model can produce plausible text while one layer is subtly wrong; only per-layer
  comparison localizes the error.
- Next: add tiny fixture models with seeded weights under `tests/fixtures`, recorded inputs and
  per-layer reference outputs from the upstream implementation, and record that producer's name
  and version beside them. Keep each fixture under 1 MiB. Run the full published models in
  `stress` tests only when a local model directory is configured.
- Done when: each model family has a fixture whose layers match the reference within a stated
  tolerance, and a mismatch names the first divergent layer and its largest error.
- Related: std.neural.006, std.neural.010, std.neural.012, std.neural.013

### std.neural.009 — Tokenize and detokenize text for the target models

- Tags: #feature #conformance #i18n
- Evidence: Whisper uses a byte-level BPE vocabulary with special task, language and timestamp
  tokens; CLIP uses its own lowercased BPE; PP-OCR recognizers use a character dictionary.
- Next: implement byte-level BPE encoding and decoding from the vocabulary and merge files
  published with each model, plus the character-dictionary decoder for CTC output.
- Done when: round trips and token identifiers match the reference tokenizers on a multilingual
  corpus, including invalid UTF-8 splits across tokens, and special tokens cannot be produced
  from ordinary text.
- Related: std.neural.010, std.neural.012, std.neural.013

### std.neural.010 — Transcribe speech with Whisper

- Tags: #feature #conformance #api #audio
- Evidence: Whisper reads 30-second windows of 80 log-mel bands (128 for large-v3) computed with
  a 400-sample FFT and a 160-sample hop at 16 kHz, then decodes text and timestamp tokens.
- Next: compute the log-mel spectrogram, run the encoder and the cached decoder from
  safetensors or GGUF weights, detect the language, and decode with temperature fallback and beam
  search. Process long recordings window by window, seeking from the last timestamp.
- Done when: `Neural.Speech` returns timed segments for a PCM buffer of any length, the fixture
  matches std.neural.008, and on a published test set the word error rate of each supported model
  size is within one point of OpenAI's implementation.
- Related: std.neural.009, std.neural.011, app.scope.audio.014, app.scope.video.021

### std.neural.011 — Make transcription faster than real time on an ordinary CPU

- Tags: #feature #optim #test #audio
- Evidence: the transcription feature is only useful in Scope if a film can be indexed in the
  background in less time than it plays.
- Next: profile the encoder and decoder on a 10-minute reference recording, then add voice
  activity detection to skip silence, word timestamps from cross-attention alignment, and
  batching of the decoder beams.
- Done when: a benchmark reports the real-time factor of each model size, Whisper base with
  `Q8_0` weights transcribes at least five times faster than real time on the reference machine,
  and the gap with whisper.cpp on the same machine, model and thread count is recorded.
- Related: std.neural.004, std.neural.005, std.neural.010

### std.neural.012 — Recognize text in pictures

- Tags: #feature #i18n #api #image
- Evidence: PP-OCR pairs a DB text detector, which returns polygons of text lines, with a CTC
  recognizer per line. Its models are published under Apache-2.0 for many scripts, as Paddle
  inference files and ONNX exports rather than safetensors.
- Next: choose between reading the ONNX exports and publishing a safetensors conversion whose
  provenance std.neural.014 records. Then take a `Pixel.Image`, resize and normalize it, detect line polygons, rectify each line,
  recognize it, and return lines with text, polygon, confidence and a reading order.
- Done when: `Neural.TextRecognition` returns ordered lines for scanned pages, photos and
  screenshots, the fixture matches std.neural.008, and character accuracy on a published
  benchmark is within one point of PaddleOCR with the same models.
- Related: std.neural.009, platform.portability.069, app.scope.image.018, app.scope.pdf.013

### std.neural.013 — Embed pictures and text in a shared space

- Tags: #feature #api #image
- Evidence: [CLIP](https://github.com/openai/CLIP) (MIT) and SigLIP map an image and a sentence
  to vectors whose cosine similarity ranks images by a text query.
- Next: implement the vision transformer and text encoder of one CLIP-family model, normalize
  their embeddings, and expose `Neural.Embedding` for images and for text.
- Done when: embeddings match the reference within tolerance and zero-shot accuracy on a
  published classification set matches the model card.
- Related: std.neural.009, app.scope.search.005

### std.neural.014 — Describe model files before loading them

- Tags: #feature #security #api
- Evidence: a model is several files (weights, vocabulary, configuration) that must match each
  other and the code that runs them.
- Next: define a model manifest with family, size, files, SHA-256, byte sizes, license and source
  URL, and check a model directory against it without reading the weights.
- Done when: a caller can list the installed models of each family, a missing, modified or
  incompatible file is reported by name before loading, and the license of every model is
  available to the application.
- Related: app.scope.040
