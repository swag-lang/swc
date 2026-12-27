# SPIR-V fixtures of SoftGpu.Spirv

Each checked-in `.spv` has an assembly source with the same stem. Tests read
the binary modules. Some exercise rejected instructions or deliberately
undefined operations, and the fault tests read source names and lines from
debug instructions inside the module. Keep those instructions with the fixture
when changing it.

With SPIRV-Tools available on `PATH`, run these commands from this directory.
The verifier was tested with SPIRV-Tools v2025.1.

```sh
python3 ../assemble.py
python3 ../assemble.py --write lanestart.spvasm
```

With no files selected, the script checks every module here and in the
[GPU compute and reflection fixtures](../spv/README.md). It assembles existing
handwritten sources for SPIR-V 1.6. Disassembled sources record the original
SPIR-V version, generator word, and ID bound in the header comments so their
binaries can be reproduced exactly. The assembler preserves numeric IDs, and
the script restores the two original metadata words. If you add an ID that
reaches the recorded bound, increase the bound in that source header.

## What they cover

| Fixtures | Content | Tests |
| --- | --- | --- |
| `farith`, `fmath`, `fcmp`, `iarith`, `uarith`, `bits`, `conv`, `vec`, `mat`, `inv`, `composite`, `controlflow`, `trans`, `nofma` | The opcodes by family. The words come from an independent float32 reference; `fmath` tolerates small rounding and FMA differences, `trans` and `inv` the error of transcendental functions and of the matrix inverse. | [generated](../../cases/functional/softgpu/spirv.generated.swg) |
| `outp` | One multiplication and one addition for each word, which some refused modules start from. | [basic](../../cases/functional/softgpu/spirv.basic.swg) |
| `reduce`, `bitvec` | Workgroup memory, barriers and atomics, and bit fields of vectors. | [compute](../../cases/functional/softgpu/spirv.compute.swg) |
| `deriv`, `disc` | The derivatives of a quad and a discarded lane. | [quad](../../cases/functional/softgpu/spirv.quad.swg) |
| `pbr` | A lighting shader, against an independent float64 calculation. | [pbr](../../cases/functional/softgpu/spirv.pbr.swg) |
| `image-*`, `texfetch` | Image instructions, on small integer texels so that the expected values are exact. `image-rect` exercises rectangle image coordinates in the interpreter. | [image](../../cases/functional/softgpu/spirv.image.swg), [other dimensions and operands](../../cases/functional/softgpu/spirv.imagekinds.swg), [atomics](../../cases/functional/softgpu/spirv.imageatomic.swg) |
| `int64` | 64-bit integers: arithmetic, shifts, comparisons, conversions, vectors and buffer atomics. | [generated](../../cases/functional/softgpu/spirv.generated.swg) |
| `narrow*` | 8 and 16-bit integers: every operation, their offsets in each kind of buffer, a switch, and the checked mode. The words come from a reference with integers of any size. | [narrow](../../cases/functional/softgpu/spirv.narrow.swg) |
| `half*` | 16-bit floats, on ties, subnormals and infinities, in the same places. The bits come from a reference with exact fractions. | [half](../../cases/functional/softgpu/spirv.half.swg) |
| `double*`, `split` | 64-bit floats, and the subgroup operations on 16 and 64-bit floats. `split` holds the forms of modf and frexp that write through a pointer. | [double](../../cases/functional/softgpu/spirv.double.swg) |
| `subgroups*` | Every subgroup operation on whole and partial subgroups, in divergent control flow and in a quad with helpers. | [subgroups](../../cases/functional/softgpu/spirv.subgroups.swg) |
| `row-major` | Columns of row-major matrices through pointers. | [rowmajor](../../cases/functional/softgpu/spirv.rowmajor.swg) |
| `large-copy` | One OpCopyMemory of 400 words, and a swap of two arrays of 200 words in the phis of a loop. | [copy](../../cases/functional/softgpu/spirv.copy.swg) |
| `variable-pointers`, `workgroup-pointer` | Pointers that move, are selected and compared. | [pointers](../../cases/functional/softgpu/spirv.pointers.swg) |
| `buffer-reference*`, `typed-address` | Device addresses, which `IBindings.memory` turns into the bytes of a buffer. | [address](../../cases/functional/softgpu/spirv.address.swg) |
| `device-address` | The addresses that the CPU device gives its buffers. | [device](../../cases/functional/cpudevice.address.swg) |
| `faults-*` | Undefined operations, each alone and behind a guard. | [faults](../../cases/functional/softgpu/spirv.faults.swg) |
| `rayquery*` | Triangles and boxes: every property of a query, rays from the helper lanes, and a query that is misused, each time alone and behind a guard. | [rayquery](../../cases/functional/softgpu/spirv.rayquery.swg) |
| `mesh-*` | Task and mesh shaders of SPV_EXT_mesh_shader. `mesh-shade` reads the `PrimitiveId` built-in with the capability MeshShadingEXT alone: either it or the Geometry one lets a fragment shader read it. | [mesh](../../cases/functional/softgpu/spirv.mesh.swg), [faults](../../cases/functional/softgpu/spirv.meshfaults.swg) |
| `spec-constant*` | Constants computed from specialization constants, which keep their defaults. | [specconstant](../../cases/functional/softgpu/spirv.specconstant.swg) |
| `interpolate` | Inputs at the centroid, at a sample and at an offset, which the rasterizer answers through `IInterpolator`. | [interpolation](../../cases/functional/softgpu/spirv.interpolation.swg) |
| `fragment-id`, `geometry` | The primitive, layer and viewport that the rasterizer gives a fragment. `geometry` is only there to be refused. | [fragmentid](../../cases/functional/softgpu/spirv.fragmentid.swg) |
| `helper` | Demotion to a helper invocation. | [helper](../../cases/functional/softgpu/spirv.helper.swg) |
| `lanestart*` | What depends on the initial state of an invocation: variables, a loop, and a ray query that is not started or lies outside its array. | [lanestart](../../cases/functional/softgpu/spirv.lanestart.swg) |

`narrow-atomic`, `narrow-refused`, `half-rounding`, `half-image`, `double-refused`, `subgroups-refused` and
`subgroups-order` hold what the parser refuses.

## Known rejections

The vertex positions of a hit triangle (`GL_EXT_ray_tracing_position_fetch`), the stages of ray tracing
pipelines, the task and mesh stages of SPV_NV_mesh_shader, geometry stages, images of 64-bit integers, and
matrices reached through a selected pointer. The capability Geometry itself is accepted, because a fragment
shader that reads the `PrimitiveId` built-in declares it.

On types that are not 32-bit wide: inputs and outputs of 16 bits (StorageInputOutput16), workgroup
blocks with 8 or 16-bit members, atomics on 8 and 16 bits, a switch on 64 bits, images, bit field and
bit scan functions, and any float rounding but to nearest even with subnormals. For subgroups: a
cluster of more than 4 invocations, and the older ballot and vote extensions.
