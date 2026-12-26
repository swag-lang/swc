# SoftGpu

SoftGpu is a CPU software GPU. It is the engine under Prism's software device and lives in the
Prism module, in `std/modules/prism/src/device/cpu/softgpu/`, as `Prism.SoftGpu`. It parses and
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

## Decoder

`Spirv.Decoder` turns the words of a module into the instructions of `Ins`, which `Spirv.Machine` runs. It
lives only during `Module.parse`. Its files in `softgpu/spirv/` follow what they decode:

- `decoder.swg` holds the decoder, what it knows of each id, and the emission of code;
- `declarations.swg` the types, constants and variables, `entrypoints.swg` the entry points and their interface;
- `instructions.swg` the dispatch of the instructions of a function, `memory.swg` those on pointers,
  `controlflow.swg` the blocks, phis and calls, `imagedecode.swg` and `int64decode.swg` those of their name;
- `forwarding.swg` finds the copies that a function does not need.

A module that is refused fails with "unsupported" and the feature when the interpreter does not run it, and
with "invalid SPIR-V" when the module itself is malformed.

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

## Task and mesh shaders

`Module.runTask` and `Module.runMesh` run one workgroup of SPV_EXT_mesh_shader each, beside
`runVertex` and `runCompute`. The payload of a task shader and the output arrays of a mesh shader
belong to the workgroup, so the decoder places them in the workgroup memory, and the invocations
advance together to `OpEmitMeshTasksEXT` and `OpSetMeshOutputsEXT` as they do to a barrier. Both
are in `softgpu/spirv/mesh.swg`.

The CPU device collects the primitives of the mesh workgroups in their order and rasterizes them as
one draw. What a primitive gives once travels as a flat varying of a first vertex of its own. The
mesh pipelines are an option, `CpuDeviceOptions.meshShaders`, off by default: a renderer may take
another path on a device that reports them. The layer and the viewport of a primitive reach the
fragment shader that reads them, as those of a vertex shader do, and do not select where it is drawn.

## Contracts with the device

- `Spirv.IBindings` gives the buffers, images and samplers of descriptors, and the buffer that holds a device
  address.
- `Spirv.IInterpolator` evaluates the inputs of a fragment quad elsewhere in its pixels, for the
  `InterpolateAt` instructions. `Raster.FragmentQuad` answers for the primitive that it is shading.
- An image of one dimension is a texture of height one, and `Image.Dimension.CubeArray` counts its layers in cubes.
- A texture is always resident, so a sparse instruction gives one residency code, which means resident.
- A specialization constant keeps its default.

## Invocation memory

A lane has one memory for its constants, its variables and the results of its instructions. A lane
that runs a module again gets back only its variables and the values that the lanes of a quad share,
which are the only words that an invocation can read before it writes them. An instruction that reads
a result in the memory of another lane must declare it with `Decoder.shareValue`, and a pointer never
reaches a word outside the variables. See `softgpu/spirv/lanestart.swg`.

A subgroup operation has nothing to declare: it reads only the lanes that wait at the same instance of
it, and each of them has computed its operand in this invocation.

## Groups of lanes

Up to four lanes run each instruction together: those of a quad, or consecutive invocations of a
workgroup. A branch that sends them to different places parts them, and they wait for each other at its
merge block. An atomic stops a group, whose lanes go on from there one after the other, so its result
does not depend on the grouping. An instruction whose result, or whose effect on another invocation,
depends on the order of the invocations must be emitted after `Ins.InOrder`, as the atomics are. See
`softgpu/spirv/lockstep.swg`.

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
- a ray query used before its initialization, a confirmed or generated hit without the candidate for it
  or outside the ray, a property of an intersection that is not there, a ray that is not valid, flags
  that exclude each other, and an acceleration structure that was not built;
- a branch, an address, a write or an output that depends on a variable never set. The machine keeps
  one mask for each word of its memory, whose bits have no value, and carries it through every
  instruction. Copying such a word, or computing with it, is not a fault;
- a task or mesh workgroup that declares more than its maximum, or declares it twice or in some of
  its invocations only, that writes past the counts it declared or before it declares them, or that
  leaves a vertex index, a position or another output of a drawn primitive without a value. A culled
  primitive, and a vertex that no primitive names, may hold anything.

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
Its SPIR-V fixtures and their sources are documented in `std/modules/prism/tests/fixtures/spirv/README.md`.
