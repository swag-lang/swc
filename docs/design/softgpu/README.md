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
- `Prism.SoftGpu.Ray` owns acceleration structures, their update and the traversal of ray queries. It
  does not choose the splits of its hierarchies: the client passes a builder, which for the CPU
  device is that of Prism's traced scene.

## Math ownership

General scalar operations such as trigonometry, logarithms, exponentials, rounding and square roots
come from `Core.Math`. SoftGpu keeps only calculations that implement a specific image, SPIR-V or
raster operation; it does not provide a second general-purpose math API.

Floating-point results follow `Core.Math` and the selected compiler configuration. Tests for those
operations belong to Core. SoftGpu tests exercise math only through its image, interpreter and
raster contracts.

## Widths and subgroups

The register layout gives a component of 8, 16 or 32 bits one word and a component of 64 bits two.
Buffers keep the bytes of their explicit layout. A module that declares only 32-bit types decodes
into the same instructions as if the other widths did not exist; the rest go through `Ins.Typed`,
see `softgpu/spirv/typed.swg`.

- An integer wraps to its width. A conversion from a float cuts towards zero.
- A 16-bit float computes in 32 bits and rounds once, to nearest even. That is the exact rounding of
  `+`, `-`, `*`, `/`, `sqrt` and `fma`, see `softgpu/spirv/half.swg`; a function of several steps
  rounds at its end only.
- A 64-bit float rounds each operation to nearest even.
- Both keep subnormals, and give one quiet NaN.

A subgroup has 4 invocations in every stage. It is the quad of a fragment shader. In a workgroup it
is a run of consecutive local indices, and the last one is partial when the size of the group is not a
multiple of 4. A vertex is alone. Since a quad is a whole subgroup, quad operations need no other rule.

An operation gathers the invocations that execute the same instance of it: the same instruction, call
and iteration of each loop. A module that uses subgroups counts its iterations, and the scheduler
releases the invocations that are the furthest behind first. Helper invocations get results without
taking part, except in shuffles, broadcasts and quad operations that read them. The rules are in
`softgpu/spirv/subgroups.swg`.

## Ray queries

The closest hit of a query depends on neither the hierarchy nor the processor, nor on the optimizer:
`softgpu/ray` and `softgpu/spirv/rayquery.swg` are strict about floats, and use products of two 32-bit
floats in 64 bits, which are exact.

- The triangle test is that of Woop, Benthin and Wald (2013). A ray exactly on an edge passes beside
  it, always on the same side, so a ray through an edge or a vertex that triangles share hits one of
  them. One exactly on the outline of a mesh may miss it.
- Hierarchy boxes are tested with a margin above the rounding of the triangle test.
- Of two triangles at the same distance, the first of the scene is hit: by instance, geometry, then
  primitive. Only the order of the candidates that a shader sees depends on the hierarchy.
- An instance whose transform has no inverse, and a primitive that is not finite or lies beyond 1e18,
  are never hit.
- A front face has its vertices clockwise from the origin of the ray, in a left-handed space of the
  object, as in Direct3D 12 and the Vulkan drivers. The transform of the instance does not change it.

## Undefined operations

A GPU may give any result for an operation that SPIR-V leaves undefined, so a CPU picture that rests
on one proves nothing. A module parsed with `checked: true` records these operations as faults, and
gives the same results as an unchecked one:

- an index outside its array, vector or matrix, or an access outside its buffer;
- an integer division by zero or one that overflows, a shift by the width or more, and a bit field
  that leaves its value;
- a math function outside its domain;
- a derivative, or an implicit level of detail, that some lanes of the quad do not reach. A lane that
  `discard` ended does not reach it, a helper lane does;
- a ray query used before its initialization, a confirmed or generated hit without the candidate for it
  or outside the ray, a property of an intersection that is not there, a ray that is not valid, flags
  that exclude each other, and an acceleration structure that was not built;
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
