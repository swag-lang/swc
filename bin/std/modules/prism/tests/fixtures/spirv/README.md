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
    glslangValidator -V --target-env vulkan1.3 -S comp  narrow.comp          -o narrow.spv
    glslangValidator -V --target-env vulkan1.3 -S comp  narrow-storage.comp  -o narrow-storage.spv
    glslangValidator -g -V --target-env vulkan1.3 -S comp  narrow-faults.comp  -o narrow-faults.spv
    spirv-as --target-env vulkan1.3 narrow-switch.spvasm   -o narrow-switch.spv
    spirv-as --target-env spv1.6    narrow-refused.spvasm  -o narrow-refused.spv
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
    spirv-as --target-env vulkan1.3 double-refused.spvasm  -o double-refused.spv
    spirv-as --target-env vulkan1.3 split.spvasm           -o split.spv
    spirv-as --target-env vulkan1.3 large-copy.spvasm      -o large-copy.spv
    spirv-as --target-env vulkan1.3 narrow-atomic.spvasm   -o narrow-atomic.spv
    spirv-as --target-env vulkan1.3 half-rounding.spvasm   -o half-rounding.spv
    spirv-as --target-env vulkan1.3 half-image.spvasm      -o half-image.spv
    spirv-as --target-env vulkan1.3 subgroups-order.spvasm -o subgroups-order.spv
    glslangValidator -g -V --target-env vulkan1.3 -S comp  faults.comp   -o faults-comp.spv
    glslangValidator -g -V --target-env vulkan1.3 -S frag  faults.frag   -o faults-frag.spv
    glslangValidator -V --target-env vulkan1.3 -S comp  rayquery.comp      -o rayquery.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  rayquery-quad.frag -o rayquery-quad.spv
    glslangValidator -g -V --target-env vulkan1.3 -S comp  rayquery-faults.comp -o rayquery-faults.spv

The `image-*` fixtures exercise image instructions with small integer texels so the expected values
are exact. [Image instruction tests](../../cases/functional/softgpu/spirv.image.swg)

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

Known rejections: the vertex positions of a hit triangle (`GL_EXT_ray_tracing_position_fetch`), the
stages of ray tracing pipelines, and mesh/task stages.

On types that are not 32-bit wide: inputs and outputs of 16 bits (StorageInputOutput16), workgroup
blocks with 8 or 16-bit members, atomics on 8 and 16 bits, a switch on 64 bits, images, bit field and
bit scan functions, and any float rounding but to nearest even with subnormals. For subgroups: a
cluster of more than 4 invocations, and the older ballot and vote extensions.
