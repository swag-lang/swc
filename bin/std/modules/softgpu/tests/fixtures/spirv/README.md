# SPIR-V fixtures of SoftGpu.Spirv

Every `.spv` file here is checked in, compiled from the GLSL file of the same name with
glslangValidator (Khronos glslang 11 or later). Rebuild one fixture with:

    glslangValidator -V --target-env vulkan1.3 -S comp  reduce.comp   -o reduce.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  deriv.frag    -o deriv.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  disc.frag     -o disc.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  pbr.frag      -o pbr.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  texfetch.frag -o texfetch.spv
    glslangValidator -V --target-env vulkan1.3 -S comp  outp.comp     -o outp.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  img_sample2d.frag      -o img_sample2d.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  img_cube.frag          -o img_cube.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  img_array.frag         -o img_array.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  img_volume.frag        -o img_volume.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  img_shadow.frag        -o img_shadow.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  img_gather.frag        -o img_gather.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  img_multisample.frag   -o img_multisample.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  img_uint.frag          -o img_uint.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  img_bindless.frag      -o img_bindless.spv
    glslangValidator -V --target-env vulkan1.3 -S comp  img_storage.comp       -o img_storage.spv

The `img_*` fixtures drive the image instructions (`cases/functional/spirv.image.swg`) over real
`SoftGpu.Image` textures whose texels are small integers, so the expected values are exact.

The opcode family fixtures (`farith`, `fmath`, `fcmp`, `iarith`, `uarith`, `bits`, `conv`, `vec`,
`mat`, `inv`, `composite`, `controlflow`, `trans`, `nofma`) and their SPIR-V binaries are
versioned alongside the input and expected words in
`cases/functional/spirv.generated.swg`. The words were computed with an independent float32
reference. `fmath` tolerates small rounding and FMA differences; `trans` and `inv` use a tolerance for transcendental functions and the matrix inverse.

The PBR test stores its expected colors from an independent float64 calculation in
`cases/functional/spirv.pbr.swg`.

`int64` covers 64-bit integer arithmetic, shifts, comparisons, conversions, `u64vec2` and
64-bit buffer atomics.

Known rejections: ray query compute shaders (capability RayQueryKHR) and mesh/task stages.
