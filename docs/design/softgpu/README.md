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

## Contracts with the device

- `Spirv.IBindings` gives the buffers, images and samplers of descriptors, and the buffer that holds a device
  address.
- `Spirv.IInterpolator` evaluates the inputs of a fragment quad elsewhere in its pixels, for the
  `InterpolateAt` instructions. `Raster.FragmentQuad` answers for the primitive that it is shading.
- An image of one dimension is a texture of height one, and `Image.Dimension.CubeArray` counts its layers in cubes.
- A texture is always resident, so a sparse instruction gives one residency code, which means resident.
- A specialization constant keeps its default.

## Undefined operations

A GPU may give any result for an operation that SPIR-V leaves undefined, so a CPU picture that rests
on one proves nothing. A module parsed with `checked: true` records these operations as faults, and
gives the same results as an unchecked one:

- an index outside its array, vector or matrix, an access outside its buffer, or a device address that no
  buffer holds or that is not aligned as the shader says;
- an interpolation at a sample that the pixel does not have, or at an offset that a device may refuse;
- an integer division by zero or one that overflows, a shift by the width or more, and a bit field
  that leaves its value;
- a math function outside its domain;
- a derivative, or an implicit level of detail, that some lanes of the quad do not reach. A lane that
  `discard` ended does not reach it, a helper lane does;
- a branch, an address, a write or an output that depends on a variable never set. The machine keeps
  one mask for each word of its memory, whose bits have no value, and carries it through every
  instruction. Copying such a word, or computing with it, is not a fault.

A fault names the instruction, the invocation, and the source line when the module has debug
information. The decoder adds the checks as instructions of their own, so an unchecked program is
the same as before and pays nothing. A checked one also keeps every intermediate value in its slot,
and runs several times slower.

`CpuDeviceOptions.checkShaders` checks every shader of a CPU device: a submission that met a fault
fails with a `ShaderFaultError`. Every CPU test of Prism opens its device this way.

A new instruction must carry the masks from its operands to its result, and check its own undefined
cases, in `softgpu/spirv/checks.swg`.

## Validation

Run `python3 tools/tool.py std test --module prism --test-file /softgpu/` for its functional tests.
Its GLSL and SPIR-V fixtures are documented in `bin/std/modules/prism/tests/fixtures/spirv/README.md`.
