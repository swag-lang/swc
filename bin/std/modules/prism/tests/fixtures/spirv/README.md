# SPIR-V fixtures of SoftGpu.Spirv

Every `.spv` file here is checked in, compiled from the GLSL file of the same name with
glslangValidator (Khronos glslang 11 or later). The following commands rebuild individual fixtures.

    glslangValidator -V --target-env vulkan1.3 -S comp  reduce.comp   -o reduce.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  deriv.frag    -o deriv.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  disc.frag     -o disc.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  pbr.frag      -o pbr.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  texfetch.frag -o texfetch.spv
    glslangValidator -V --target-env vulkan1.3 -S comp  outp.comp     -o outp.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  image-sample-2d.frag   -o image-sample-2d.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  image-cube.frag        -o image-cube.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  image-array.frag       -o image-array.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  image-volume.frag      -o image-volume.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  image-shadow.frag      -o image-shadow.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  image-gather.frag      -o image-gather.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  image-multisample.frag -o image-multisample.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  image-uint.frag        -o image-uint.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  image-bindless.frag    -o image-bindless.spv
    glslangValidator -V --target-env vulkan1.3 -S comp  image-storage.comp     -o image-storage.spv
    glslangValidator -V --target-env vulkan1.3 -S comp  bitvec.comp   -o bitvec.spv
    glslangValidator -V --target-env vulkan1.3 -S comp  lanestart.comp -o lanestart.spv
    glslangValidator -V --target-env vulkan1.3 -S comp  lanestart-rayquery.comp -o lanestart-rayquery.spv
    glslangValidator -V --target-env vulkan1.3 -S comp  typed-address.comp -o typed-address.spv
    glslangValidator -V --target-env vulkan1.3 -S comp  spec-constant-typed.comp -o spec-constant-typed.spv
    glslangValidator -V --target-env vulkan1.3 -S task  mesh-subgroups.glsl -o mesh-subgroups-task.spv
    glslangValidator -DMESH -V --target-env vulkan1.3 -S mesh  mesh-subgroups.glsl -o mesh-subgroups-mesh.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  fragment-id.frag -o fragment-id.spv
    glslangValidator -V --target-env vulkan1.3 -S geom  geometry.geom    -o geometry.spv
    glslangValidator -V --target-env vulkan1.3 -S comp  spec-constant.comp -o spec-constant.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  interpolate.frag -o interpolate.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  helper.frag      -o helper.spv
    glslangValidator -V --target-env vulkan1.3 -S comp  image-atomic.comp -o image-atomic.spv
    glslangValidator -V --target-env vulkan1.3 -S comp  image-atomic-fault.comp -o image-atomic-fault.spv
    glslangValidator -V --target-env vulkan1.3 -S comp  image-int64.comp -o image-int64.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  image-cube-array.frag -o image-cube-array.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  image-line.frag   -o image-line.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  image-clamp.frag  -o image-clamp.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  image-sparse.frag -o image-sparse.spv
    glslangValidator -G --target-env opengl    -S frag  image-rect.frag   -o image-rect.spv
    glslangValidator -V --target-env vulkan1.3 -S comp  buffer-reference.comp -o buffer-reference.spv
    glslangValidator -V --target-env vulkan1.3 -S comp  buffer-reference-fault.comp -o buffer-reference-fault.spv
    glslangValidator -g -V --target-env vulkan1.3 -S comp  faults.comp   -o faults-comp.spv
    glslangValidator -g -V --target-env vulkan1.3 -S frag  faults.frag   -o faults-frag.spv
    glslangValidator -V --target-env vulkan1.3 -S task  mesh-launch.task       -o mesh-launch.spv
    glslangValidator -V --target-env vulkan1.3 -S mesh  mesh-quads.mesh        -o mesh-quads.spv
    glslangValidator -V --target-env vulkan1.3 -S mesh  mesh-topology.mesh     -o mesh-lines.spv
    glslangValidator -DPOINTS -V --target-env vulkan1.3 -S mesh  mesh-topology.mesh -o mesh-points.spv
    glslangValidator -g -V --target-env vulkan1.3 -S mesh  mesh-faults.mesh  -o mesh-faults-mesh.spv
    glslangValidator -g -V --target-env vulkan1.3 -S task  mesh-faults.task  -o mesh-faults-task.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  mesh-shade.frag        -o mesh-shade-geometry.spv
    spirv-dis mesh-shade-geometry.spv | grep -v 'OpCapability Geometry' | spirv-as --target-env vulkan1.3 --preserve-numeric-ids - -o mesh-shade.spv
    glslangValidator -V --target-env vulkan1.3 -S comp  narrow.comp          -o narrow.spv
    glslangValidator -V --target-env vulkan1.3 -S comp  narrow-storage.comp  -o narrow-storage.spv
    glslangValidator -g -V --target-env vulkan1.3 -S comp  narrow-faults.comp  -o narrow-faults.spv
    glslangValidator -V --target-env vulkan1.3 -S comp  subgroups.comp         -o subgroups.spv
    glslangValidator -V --target-env vulkan1.3 -S comp  subgroups-flow.comp    -o subgroups-flow.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  subgroups.frag         -o subgroups-frag.spv
    glslangValidator -g -V --target-env vulkan1.3 -S comp  subgroups-faults.comp  -o subgroups-faults.spv
    glslangValidator -V --target-env vulkan1.3 -S comp  subgroups-refused.comp -o subgroups-refused.spv
    glslangValidator -V --target-env vulkan1.3 -S comp  half.comp            -o half.spv
    glslangValidator -V --target-env vulkan1.3 -S comp  half-storage.comp    -o half-storage.spv
    glslangValidator -g -V --target-env vulkan1.3 -S comp  half-faults.comp     -o half-faults.spv
    glslangValidator -V --target-env vulkan1.3 -S comp  row-major.comp       -o row-major.spv
    glslangValidator -V --target-env vulkan1.3 -S vert  subgroups.vert         -o subgroups-vert.spv
    glslangValidator -V --target-env vulkan1.3 -S comp  double.comp          -o double.spv
    glslangValidator -V --target-env vulkan1.3 -S comp  double-storage.comp  -o double-storage.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  double.frag          -o double-frag.spv
    glslangValidator -g -V --target-env vulkan1.3 -S comp  double-faults.comp  -o double-faults.spv
    glslangValidator -V --target-env vulkan1.3 -S comp  rayquery.comp      -o rayquery.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  rayquery-quad.frag -o rayquery-quad.spv
    glslangValidator -g -V --target-env vulkan1.3 -S comp  rayquery-faults.comp -o rayquery-faults.spv

GLSL cannot write some instructions. Those fixtures are assembled from a `.spvasm` file with SPIRV-Tools:

    spirv-as --target-env vulkan1.3 spec-constant-fault.spvasm -o spec-constant-fault.spv
    spirv-as --target-env vulkan1.3 variable-pointers.spvasm   -o variable-pointers.spv
    spirv-as --target-env vulkan1.3 workgroup-pointer.spvasm   -o workgroup-pointer.spv
    spirv-as --target-env vulkan1.3 narrow-switch.spvasm   -o narrow-switch.spv
    spirv-as --target-env spv1.6    narrow-refused.spvasm  -o narrow-refused.spv
    spirv-as --target-env vulkan1.3 double-refused.spvasm  -o double-refused.spv
    spirv-as --target-env vulkan1.3 split.spvasm           -o split.spv
    spirv-as --target-env vulkan1.3 large-copy.spvasm      -o large-copy.spv
    spirv-as --target-env vulkan1.3 narrow-atomic.spvasm   -o narrow-atomic.spv
    spirv-as --target-env vulkan1.3 half-rounding.spvasm   -o half-rounding.spv
    spirv-as --target-env vulkan1.3 half-image.spvasm      -o half-image.spv
    spirv-as --target-env vulkan1.3 subgroups-order.spvasm -o subgroups-order.spv

The `image-*` fixtures exercise image instructions with small integer texels so the expected values
are exact. [Image instruction tests](../../cases/functional/softgpu/spirv.image.swg),
[other dimensions and operands](../../cases/functional/softgpu/spirv.imagekinds.swg) and
[atomic operations](../../cases/functional/softgpu/spirv.imageatomic.swg). Vulkan has no rectangle image, so
`image-rect` is compiled for OpenGL.

The opcode family fixtures (`farith`, `fmath`, `fcmp`, `iarith`, `uarith`, `bits`, `conv`, `vec`,
`mat`, `inv`, `composite`, `controlflow`, `trans`, `nofma`) and their SPIR-V binaries are versioned
alongside the input and expected words. The words came from an independent float32 reference.
`fmath` tolerates small rounding and FMA differences. `trans` and `inv` use a tolerance for
transcendental functions and the matrix inverse.
[Opcode tests](../../cases/functional/softgpu/spirv.generated.swg)

The PBR test stores expected colors from an independent float64 calculation.
[PBR test](../../cases/functional/softgpu/spirv.pbr.swg)

`int64` covers 64-bit integer arithmetic, shifts, comparisons, conversions, `u64vec2` and
64-bit buffer atomics.

The `narrow` fixtures cover 8 and 16-bit integers: every operation, the byte offsets of each kind of
buffer, a switch, and what a checked module reports. The two `.spvasm` ones hold what GLSL cannot
write. The expected words come from a reference with integers of any size.
[Narrow integer tests](../../cases/functional/softgpu/spirv.narrow.swg)

The `subgroups` fixtures cover every subgroup operation on whole and partial subgroups, in divergent
control flow and in a quad with helpers, with a subgroup of 4 invocations.
[Subgroup tests](../../cases/functional/softgpu/spirv.subgroups.swg)

The `half` fixtures cover 16-bit floats: every operation on ties, subnormals and infinities, their
layout in each kind of buffer, and what a checked module reports. The expected bits come from a
reference with exact fractions.
[16-bit float tests](../../cases/functional/softgpu/spirv.half.swg)

The `double` fixtures do the same for 64-bit floats, with the subgroup operations on 16 and 64-bit
floats. `split.spvasm` holds the forms of modf and frexp that write through a pointer.
[64-bit float tests](../../cases/functional/softgpu/spirv.double.swg)

`row-major.comp` reads and writes columns of row-major matrices through pointers.
[Row-major tests](../../cases/functional/softgpu/spirv.rowmajor.swg)

`large-copy.spvasm` copies 400 words with one OpCopyMemory, then swaps two arrays of 200 words in the
phis of a loop. [Large copy tests](../../cases/functional/softgpu/spirv.copy.swg)

`narrow-atomic`, `half-rounding`, `half-image` and `subgroups-order` hold what the parser refuses.

The `faults` fixtures run undefined operations, each alone and behind a guard. They keep their debug
information, so a fault has its line. [Fault tests](../../cases/functional/softgpu/spirv.faults.swg)

The `rayquery` fixtures trace triangles and boxes. `rayquery` writes every property of a query,
`rayquery-quad` traces from the helper lanes too, and `rayquery-faults` misuses a query, each time
alone and behind a guard. [Ray query tests](../../cases/functional/softgpu/spirv.rayquery.swg)

The `mesh-*` fixtures run task and mesh shaders of SPV_EXT_mesh_shader. `mesh-shade` reads
`gl_PrimitiveID` with the capability MeshShadingEXT alone, without the Geometry one that
glslangValidator adds: either lets a fragment shader read it.
[Mesh tests](../../cases/functional/softgpu/spirv.mesh.swg) and
[mesh fault tests](../../cases/functional/softgpu/spirv.meshfaults.swg)

`spec-constant` computes constants from specialization constants, which keep their defaults: the interpreter has no
specialization. [Specialization constant tests](../../cases/functional/softgpu/spirv.specconstant.swg)

`interpolate` reads its inputs at the centroid, at a sample and at an offset. The rasterizer answers through
`IInterpolator`. [Interpolation tests](../../cases/functional/softgpu/spirv.interpolation.swg)

`buffer-reference` follows device addresses, which `IBindings.memory` turns into the bytes of a buffer.
[Device address tests](../../cases/functional/softgpu/spirv.address.swg)

`fragment-id` writes the primitive, layer and viewport that the rasterizer gives a fragment. `geometry` is only there
to be refused. [Fragment identifier tests](../../cases/functional/softgpu/spirv.fragmentid.swg)

The `lanestart` fixtures depend on the initial state of an invocation: variables, a loop, and a ray
query that is not started or lies outside its array.
[Lane start tests](../../cases/functional/softgpu/spirv.lanestart.swg)

The `typed-address`, `spec-constant-typed` and `mesh-subgroups` fixtures join the 8, 16 and 64-bit types
and the subgroups to device addresses, specialization constants and the task and mesh stages.

Known rejections: the vertex positions of a hit triangle (`GL_EXT_ray_tracing_position_fetch`), the
stages of ray tracing pipelines, the task and mesh stages of SPV_NV_mesh_shader, geometry stages,
images of 64-bit integers, and matrices reached through a selected pointer. The capability Geometry itself is
accepted, because a fragment shader that reads `gl_PrimitiveID` declares it.

On types that are not 32-bit wide: inputs and outputs of 16 bits (StorageInputOutput16), workgroup
blocks with 8 or 16-bit members, atomics on 8 and 16 bits, a switch on 64 bits, images, bit field and
bit scan functions, and any float rounding but to nearest even with subnormals. For subgroups: a
cluster of more than 4 invocations, and the older ballot and vote extensions.
