# SPIR-V fixtures of SoftGpu.Spirv

Every `.spv` file here is checked in, compiled from the GLSL file of the same name with
glslangValidator (Khronos glslang 11 or later). Rebuild one fixture with:

    glslangValidator -V --target-env vulkan1.3 -S comp  reduce.comp   -o reduce.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  deriv.frag    -o deriv.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  disc.frag     -o disc.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  pbr.frag      -o pbr.spv
    glslangValidator -V --target-env vulkan1.3 -S frag  texfetch.frag -o texfetch.spv
    glslangValidator -V --target-env vulkan1.3 -S comp  outp.comp     -o outp.spv

The opcode family fixtures (`farith`, `fmath`, `fcmp`, `iarith`, `uarith`, `bits`, `conv`, `vec`,
`mat`, `inv`, `composite`, `controlflow`, `trans`, `nofma`) and
`cases/functional/spirv.generated.swg` are produced together by `python3 build.py` (needs numpy),
which holds the GLSL of each family and a float32 reference that computes the exact expected bits.
`trans` and `inv` are compared within a tolerance: transcendental functions belong to SoftGpu.Det
and the inverse is checked against float64.

`prism/` holds a corpus of real Prism shaders, assembled with the prelude of the Vulkan device
(`.glsl`) and compiled with the command above, the stage chosen from the name (`cull.comp`,
`fullscreen.vert`, ...). `pbr_reference.py` prints the float64 values that `pbr.frag` is compared
with.
