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

The `faults` fixtures run undefined operations, each alone and behind a guard. They keep their debug
information, so a fault has its line. [Fault tests](../../cases/functional/softgpu/spirv.faults.swg)

The `rayquery` fixtures trace triangles and boxes. `rayquery` writes every property of a query,
`rayquery-quad` traces from the helper lanes too, and `rayquery-faults` misuses a query, each time
alone and behind a guard. [Ray query tests](../../cases/functional/softgpu/spirv.rayquery.swg)

Known rejections: the vertex positions of a hit triangle (`GL_EXT_ray_tracing_position_fetch`), the
stages of ray tracing pipelines, and mesh/task stages.
