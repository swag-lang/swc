# SoftGpu

SoftGpu is a CPU software GPU. It is the engine under Prism's software device and lives in the
Prism module, in `bin/std/modules/prism/src/device/cpu/softgpu/`, as `Prism.SoftGpu`. It parses and
executes SPIR-V, samples image textures, rasterizes primitives and merges fragment outputs. It
knows nothing of the rest of Prism, depends on Core only, and uses `Core.Math` for general
floating-point operations.

## Layers

- `Prism.SoftGpu.Image` owns texture storage, formats, decoding, samplers and shader image operations.
- `Prism.SoftGpu.Spirv` owns SPIR-V parsing, entry-point metadata, instruction execution and bindings.
- `Prism.SoftGpu.Raster` owns clipping, primitive setup, rasterization, interpolation, depth/stencil tests
  and color merging.

## Math ownership

General scalar operations such as trigonometry, logarithms, exponentials, rounding and square roots
come from `Core.Math`. SoftGpu keeps only calculations that implement a specific image, SPIR-V or
raster operation; it does not provide a second general-purpose math API.

Floating-point results follow `Core.Math` and the selected compiler configuration. Tests for those
operations belong to Core. SoftGpu tests exercise math only through its image, interpreter and
raster contracts.

## Validation

Run `python3 tools/tool.py std test --module prism --test-file /softgpu/` for its functional tests.
Its GLSL and SPIR-V fixtures are documented in `bin/std/modules/prism/tests/fixtures/spirv/README.md`.
