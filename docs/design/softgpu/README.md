# SoftGpu

SoftGpu is a CPU software GPU implemented as a standard module. It parses and executes SPIR-V,
samples image textures, rasterizes primitives and merges fragment outputs. It depends on Core and
uses `Core.Math` for general floating-point operations.

## Layers

- `SoftGpu.Image` owns texture storage, formats, decoding, samplers and shader image operations.
- `SoftGpu.Spirv` owns SPIR-V parsing, entry-point metadata, instruction execution and bindings.
- `SoftGpu.Raster` owns clipping, primitive setup, rasterization, interpolation, depth/stencil tests
  and color merging.

## Math ownership

General scalar operations such as trigonometry, logarithms, exponentials, rounding and square roots
come from `Core.Math`. SoftGpu keeps only calculations that implement a specific image, SPIR-V or
raster operation; it does not provide a second general-purpose math API.

Floating-point results follow `Core.Math` and the selected compiler configuration. Tests for those
operations belong to Core. SoftGpu tests exercise math only through its image, interpreter and
raster contracts.

## Validation

Run `python3 tools/tool.py std test softgpu` for the module's functional tests. Its GLSL and SPIR-V
fixtures are documented in `bin/std/modules/softgpu/tests/fixtures/spirv/README.md`.
