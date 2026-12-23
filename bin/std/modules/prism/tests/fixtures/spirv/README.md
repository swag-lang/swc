# SPIR-V fixtures of SoftGpu.Spirv

Every `.spv` file here is checked in. After changing a source, compile its module again in one of the
three ways below. A module has the name of its source unless a table says otherwise.

## With the compiler of Prism

This is the way of every GLSL source that the next section does not list:

    swc run -f <repository>/tools/std/prism/shaders/compile-shader.swgs -bc release --run-arg reduce.comp --run-arg reduce.spv

`image-sample-2d.frag` is the exception: it writes ten outputs and the compiler accepts eight, so
its module cannot be compiled again from the source as it is. `faults.comp` and `faults.frag` give
`faults-comp.spv` and `faults-frag.spv`, and keep their debug information: add `--run-arg debug`.

## With glslangValidator

These sources use features of the language that the compiler of Prism may not accept. They need Khronos
glslang 11 or later, which finds the stage in the extension:

    glslangValidator -V --target-env vulkan1.3 lanestart.comp -o lanestart.spv

- Compute: `buffer-reference`, `buffer-reference-fault`, `device-address`, `double`, `double-storage`, `half`,
  `half-storage`, `image-atomic`, `image-atomic-fault`, `image-int64`, `lanestart`, `lanestart-rayquery`,
  `narrow`, `narrow-storage`, `rayquery`, `row-major`, `spec-constant`, `spec-constant-typed`, `subgroups`,
  `subgroups-flow`, `subgroups-refused`, `typed-address`.
- Fragment: `fragment-id`, `helper`, `image-clamp`, `image-cube-array`, `image-line`, `image-sparse`,
  `interpolate`, `rayquery-quad`.
- Geometry: `geometry`. Mesh: `mesh-quads`.
- Compute with debug information, `-g`: `double-faults`, `half-faults`, `narrow-faults`, `rayquery-faults`,
  `subgroups-faults`.

The others have another module name or other options:

| Source | Options | Module |
| --- | --- | --- |
| `double.frag` | | `double-frag.spv` |
| `image-rect.frag` | `-G --target-env opengl` in place of the Vulkan ones | `image-rect.spv` |
| `mesh-faults.mesh` | `-g` | `mesh-faults-mesh.spv` |
| `mesh-faults.task` | `-g` | `mesh-faults-task.spv` |
| `mesh-launch.task` | | `mesh-launch.spv` |
| `mesh-subgroups.glsl` | `-S task` | `mesh-subgroups-task.spv` |
| `mesh-subgroups.glsl` | `-DMESH -S mesh` | `mesh-subgroups-mesh.spv` |
| `mesh-topology.mesh` | | `mesh-lines.spv` |
| `mesh-topology.mesh` | `-DPOINTS` | `mesh-points.spv` |
| `subgroups.frag` | | `subgroups-frag.spv` |
| `subgroups.vert` | | `subgroups-vert.spv` |

`mesh-shade.frag` loses the capability Geometry that glslangValidator adds:

    glslangValidator -V --target-env vulkan1.3 mesh-shade.frag -o mesh-shade-geometry.spv
    spirv-dis mesh-shade-geometry.spv | grep -v 'OpCapability Geometry' | spirv-as --target-env vulkan1.3 --preserve-numeric-ids - -o mesh-shade.spv

## With SPIRV-Tools

GLSL cannot write some instructions. Those fixtures are assembled from a `.spvasm` file, for the
environment `spv1.6` in the case of `narrow-refused`:

    spirv-as --target-env vulkan1.3 split.spvasm -o split.spv

## What they cover

| Fixtures | Content | Tests |
| --- | --- | --- |
| `farith`, `fmath`, `fcmp`, `iarith`, `uarith`, `bits`, `conv`, `vec`, `mat`, `inv`, `composite`, `controlflow`, `trans`, `nofma` | The opcodes by family. The words come from an independent float32 reference; `fmath` tolerates small rounding and FMA differences, `trans` and `inv` the error of transcendental functions and of the matrix inverse. | [generated](../../cases/functional/softgpu/spirv.generated.swg) |
| `outp` | One multiplication and one addition for each word, which some refused modules start from. | [basic](../../cases/functional/softgpu/spirv.basic.swg) |
| `reduce`, `bitvec` | Workgroup memory, barriers and atomics, and bit fields of vectors. | [compute](../../cases/functional/softgpu/spirv.compute.swg) |
| `deriv`, `disc` | The derivatives of a quad and a discarded lane. | [quad](../../cases/functional/softgpu/spirv.quad.swg) |
| `pbr` | A lighting shader, against an independent float64 calculation. | [pbr](../../cases/functional/softgpu/spirv.pbr.swg) |
| `image-*`, `texfetch` | Image instructions, on small integer texels so that the expected values are exact. Vulkan has no rectangle image, so `image-rect` is compiled for OpenGL. | [image](../../cases/functional/softgpu/spirv.image.swg), [other dimensions and operands](../../cases/functional/softgpu/spirv.imagekinds.swg), [atomics](../../cases/functional/softgpu/spirv.imageatomic.swg) |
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
| `mesh-*` | Task and mesh shaders of SPV_EXT_mesh_shader. `mesh-shade` reads `gl_PrimitiveID` with the capability MeshShadingEXT alone: either it or the Geometry one lets a fragment shader read it. | [mesh](../../cases/functional/softgpu/spirv.mesh.swg), [faults](../../cases/functional/softgpu/spirv.meshfaults.swg) |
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
shader that reads `gl_PrimitiveID` declares it.

On types that are not 32-bit wide: inputs and outputs of 16 bits (StorageInputOutput16), workgroup
blocks with 8 or 16-bit members, atomics on 8 and 16 bits, a switch on 64 bits, images, bit field and
bit scan functions, and any float rounding but to nearest even with subnormals. For subgroups: a
cluster of more than 4 invocations, and the older ballot and vote extensions.
