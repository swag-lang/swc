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

GLSL cannot write some instructions. Those fixtures are assembled from a `.spvasm` file with SPIRV-Tools:

    spirv-as --target-env vulkan1.3 spec-constant-fault.spvasm -o spec-constant-fault.spv
    spirv-as --target-env vulkan1.3 variable-pointers.spvasm   -o variable-pointers.spv
    spirv-as --target-env vulkan1.3 workgroup-pointer.spvasm   -o workgroup-pointer.spv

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

The `faults` fixtures run undefined operations, each alone and behind a guard. They keep their debug
information, so a fault has its line. [Fault tests](../../cases/functional/softgpu/spirv.faults.swg)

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

Known rejections: ray query compute shaders (capability RayQueryKHR), the task and mesh stages of
SPV_NV_mesh_shader, geometry stages,
images of 64-bit integers, and matrices reached through a selected pointer. The capability Geometry itself is
accepted, because a fragment shader that reads `gl_PrimitiveID` declares it.
