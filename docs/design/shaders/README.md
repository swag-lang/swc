# Shaders in Swag

Status: proposal. Nothing on this page exists yet, and no backlog entry depends on it.

`swc` learns a second kind of target, SPIR-V, and shaders become ordinary Swag functions. The GLSL compiler of Prism
goes away, with the GLSL sources of Prism, then those of Pixel.

## Goals

1. **One language.** A shader uses the structs, methods, operators, generics, constants and modules of Swag. No new
   keyword, no dialect, no text assembled at run time.
2. **One declaration for both sides.** The structure that the CPU fills is the one that the shader reads.
3. **Mistakes are build errors.** `swc sema` checks every shader that a program uses.
4. **No front end at run time.** A program ships SPIR-V. Prism only specializes it.
5. **The same speed or better**, and the same pictures within the tolerance of the goldens.

It does not aim at other targets than Vulkan in the first version, nor at bit-identical results between the GLSL
shaders and their replacements.

## What exists today

| Part | Size | Fate |
| --- | --- | --- |
| GLSL sources of Prism | 136 files, 27,333 lines | Rewritten in Swag |
| GLSL compiler of Prism, `device/vulkan/api/shader/glsl` | 27,161 lines, of which about 9,300 optimize and write SPIR-V | Removed |
| Reflection, layout, remap and cook around it | about 1,060 lines, with a public API | Reflection stays for foreign SPIR-V, the rest goes |
| GLSL 3.30 sources of Pixel | 15 files, 966 lines | Last phase |

What the port has to cover, counted in the shaders of Prism:

- 54 compute shaders of 136 files hold more than half of the lines. One task and one mesh shader. No subgroup
  operation, no half float, no ray tracing stage.
- `atomicAdd` and its siblings (161 uses), `barrier` (74), ray queries, `texelFetch`, `textureLod`, `textureGather`,
  storage images, 64-bit integers, and `precise` (62).
- About 440 conditions of the preprocessor. A material permutation is a 64-bit `ShaderKey` found when a model is
  opened, so the set of permutations is not known when the program is built.
- 60 structures named `...Push` or `...Constants` in the Swag sources of Prism. Many are written a second time in
  GLSL, where nothing checks that the two agree. `ScreenAntiAliasingConstants` has 19 fields, and all its textures are
  `u32`.

## What a shader looks like

The samples show the proposed API. They do not compile today.

```swag
using Core.Math

// Filled by the renderer, read by the shader. A `Gpu.Buffer` or a `Gpu.Texture2D` is a bindless index of four bytes.
struct CullPush
{
    viewProjection: Matrix4x4
    viewport:       Vector4
    bounds:         Gpu.Buffer!{BlockBounds}
    arguments:      Gpu.Buffer!{Gpu.DrawArguments}
    blockCount:     u32
    firstArgument:  u32
}

#[Swag.Shader(.Compute), Swag.Workgroup(64)]
func cullBlocks(push: CullPush)
{
    let index = Gpu.globalInvocationId().x
    if index >= push.blockCount
    {
        return
    }

    let block     = push.bounds[index]
    var arguments = block.drawArguments(index)
    if not block.isScreen() and isOutside(block, push.viewProjection)
    {
        arguments.instanceCount = 0
    }

    push.arguments[push.firstArgument + index] = arguments
}
```

A vertex and a fragment stage share the structure that travels between them:

```swag
struct PointVaryings
{
    #[Swag.ShaderField(.Position)]
    position: Vector4
    local:    Vector2
    #[Swag.ShaderField(.Flat)]
    color:    Vector4
}

#[Swag.Shader(.Vertex)]
func pointVertex(push: DebugPush)->PointVaryings { ... }

#[Swag.Shader(.Fragment)]
func pointFragment(input: PointVaryings, push: DebugPush)->Vector4 { ... }
```

The program names the functions, not their text:

```swag
let sources = ShaderSources{name: "points", vertex: Swag.shaderOf(pointVertex), fragment: Swag.shaderOf(pointFragment)}
```

### Rules of the surface

- **Entry points.** `Swag.Shader` marks a function that a GPU starts. Any other function is usable from a shader when
  its code is, so a lighting formula is written once, called by a shader and by a `#test`.
- **Parameters.** An entry point has at most three. The one marked `#[Swag.Specialize]` is its
  [specialization](#permutations). The one whose structure has a `ShaderField`, or that is marked
  `#[Swag.StageInput]`, is what the previous stage gives. The remaining one is the push constants.
- **`Swag.shaderOf(f)`** is a constant of type `Swag.ShaderCode`: the words, the stage, the size and the fields of the
  push constants, the inputs and outputs, and the features that the code needs. It asks for the compilation of `f`, as
  a call asks for the one of a generic function.
- **Values of the stage** are functions of the module `gpu`: `Gpu.globalInvocationId()`, `Gpu.fragmentPosition()`,
  `Gpu.dFdx(v)`. One used in a stage that does not have it is an error, with the path of calls from the entry point.
- **Workgroup memory** is a global variable with `#[Swag.WorkgroupShared]`.
- **Swizzles.** `.xy`, `.xyz`, `.rgb`, `.zw` and `.yz` are fields that share the storage of the others with
  `Swag.Offset`, so they can be written. That covers more than 95% of the swizzles of Prism. The few others, such as
  `.yx`, are methods.
- **Matrices.** `Matrix4x4` transforms row vectors and is stored by rows. GLSL reads the same bytes by columns and
  transforms column vectors. The data does not change; `m * v` in GLSL becomes the transform of `v` by `m` of
  `Core.Math`.
- **Floats.** A product and a sum may be fused, as in GLSL. `#[Swag.StrictFloat]`, on a function or a block, replaces
  `precise`: its operations get `NoContraction`.

### What a shader cannot do

An error names what is refused, where, and the calls that lead there:

- allocate, fail with an error, use the context, a string at run time, an `any`, an interface, or the address of a
  function;
- call itself, directly or not;
- write a global variable that is not `WorkgroupShared`;
- use an address whose memory is not known when it is compiled, such as one chosen between a local array and a buffer.

`f64` is refused unless the entry point asks for it, since a literal or a helper that uses it by accident is slow. The
analysis of the values of `swc` (null, division, bounds, domains) runs on shaders as on the rest.

## Layers

```text
Swag sources --> tree --> semantic --> IR --> optimizer (x64 plan) --> x64
                             |
                             +-------> IR --> optimizer (GPU plan) --> addresses --> structure --> SPIR-V
```

| Part | Place | Content |
| --- | --- | --- |
| Attributes, `shaderOf`, GPU intrinsics | `runtime/gpu.swg` | What the compiler implements |
| Module `gpu` | `std/modules/gpu` | Bindless handles, integer vectors, textures, atomics, ray queries. Depends on `core` only |
| Device program | `std/modules/compiler/src/semantic` | Lowering for the GPU, and the refusals above |
| GPU plan | `std/modules/compiler/src/ir/optimizer` | Which passes run, and the traits of the new operations |
| SPIR-V backend | `std/modules/compiler/src/backend/spirv` | Addresses, control flow, types, writer |
| Specializer | `std/modules/prism/src/device/vulkan` | Sets constants in SPIR-V and removes dead code |

### Device program

The semantic layer lowers the tree straight to IR, and a target changes what it finds: `#cpu`, `#static if`, the
meaning of `Math.sin`. So the shaders of a program are lowered as a second program, with the same trees, as
`module.swg` already is. Everything in it is compiled only when an entry point reaches it, as in an imported module.
The host program gets the words in its data. A program without `shaderOf` pays nothing.

`#cpu` is `"spirv"` there. A module can then give another body to a function; the runtime does it for `Math.sin` and
the others, which become one instruction instead of a table of `f64`.

### Why start from the IR

Three ways were compared.

| Way | For | Against |
| --- | --- | --- |
| Print GLSL from the tree and keep the compiler of Prism | Quick first picture | Two compilers forever, and generics, macros and operators have to be lowered anyway |
| A second typed representation for shaders | Keeps vectors and structures | The semantic layer writes IR everywhere: a second path through it, for each feature of the language |
| **SPIR-V from the existing IR** | Every feature of the language works at once, and the optimizer is there | Vectors, structures and loops have to be found again |

The third one was checked on the current compiler with a small loop over an array of lights: a structure with two
vectors, operators on vectors, a call with an early return, `continue` and `break`. The IR of the optimizer has no
call, no stack variable and no copy of a structure left. Each address is a parameter, or constant data, plus an
offset. What remains is arithmetic on `f32` and loads of 4 bytes, the shape that DXIL gives to Direct3D drivers.

The same dump shows what the x64 plan does that a GPU does not want: the loop counter became 64 bits wide, and two
neighbor floats are copied as one `I64`. Hence a plan of its own.

### GPU plan

- It keeps the inliner with other limits, promotion of slots, value numbering, forwarding of loads and stores,
  folding, loop invariants and dead code.
- It leaves out what is shaped for x64: wide loop counters, merged copies, vectorization, constant splitting,
  unrolling and rotation of loops.
- Large functions stay calls. Prism measured that inlining all of them costs tens of seconds in the driver, and that
  copying a function with several returns raises the estimated cost of its shaders by 31%
  ([measures](../../../std/modules/prism/src/device/vulkan/api/shader/glsl/README.md#optimization)). A structure
  passed by address and only read becomes values, and a result by address becomes a returned structure.
- `IrTraits` gets `Convergent`, for barriers, derivatives and samples with an implicit level. No pass may move such an
  instruction under another condition, nor merge two of them, nor copy one.

### New operations of the IR

One operation, `Gpu`, whose `detail` names the function and whose operands are a list, as those of a call. A sample of
a texture gives four floats: its result is a `V128`, and `Packed` already has `Extract` to take a lane. So the slots
stay promotable and no new type is needed. A ray query is a stack slot that only `Gpu` operations use.

Atomics of the GPU are `Gpu` operations too. Those of the IR order all memory, which a shader must not pay for, and
lack minimum and maximum.

### Addresses

SPIR-V has no address that is a number, except for physical storage. The backend gives a memory to each address of the
IR:

| Memory | Address in the IR | In SPIR-V |
| --- | --- | --- |
| Buffer | Descriptor in the high 32 bits, byte offset in the low ones | Two `u32`, then an access to the bindless table |
| Push constants | Offset | Member of the block |
| Workgroup | Offset in the shared data | `Workgroup` variable |
| Local array that stays in memory | Slot and offset | `Function` variable |
| Constant table | Offset in the module data | Constant composite |

Only the *memory* has to be known at compile time. A pointer chosen between two buffers works, since it is only a pair
of numbers, and no 64-bit arithmetic is written.

Buffers are arrays of `u32`, as the byte address buffers of HLSL, and seen as `uvec2` or `uvec4` where the alignment
and the neighbors allow it. The layout of a structure is then exactly the one of Swag: no `std140`, no `std430`, no
padding to add by hand.

An index of a table gets `NonUniform` unless it comes from the push constants or from constants. Today `nonuniformEXT`
marks every access of the prelude. `Gpu.uniform(index)` states it where the compiler cannot see it.

### Control flow

SPIR-V wants each loop and each selection to name its merge block. The code of Swag has no `goto`, so its graph is
reducible, and the backend rebuilds the structure from dominance after the optimizer. An exit that crosses several
levels uses a variable that tells where to go. Every module of the tests goes through `spirv-val` when it is
installed.

## Permutations

The preprocessor is replaced by two tools, chosen by who knows the value.

**The program knows it when it is built: a generic constant.** The pass, the traversal of rays, the filter of a blur.
The code is different for each, and `#static if` chooses the declarations.

```swag
#[Swag.Shader(.Compute), Swag.Workgroup(8, 8)]
func traceProbes!{Hardware: bool}(push: ProbePush) { ... }
```

**The scene decides it: a specialization.** The parameter is a structure that the renderer already has.

```swag
#[Swag.Shader(.Fragment)]
func shadeMaterial!{Pass: ShadingPass}(input: SurfaceVaryings, push: DrawPush, #[Swag.Specialize] key: ShaderKey)->Vector4
{
    var normal = input.normal.normalized()
    if key.hasTexture(.Normal)
    {
        normal = perturbedNormal(input, push, normal)
    }
    ...
}
```

Its words become specialization constants of SPIR-V, and the conditions are ordinary ones. Prism gives the key of the
material to the specializer, which sets the constants, folds the conditions that depend on them and removes the code
and the inputs that nothing uses. The driver then gets a module as small as today. The result is cached with the hash
of the module and the key, as `Prism.ShaderCache` does now.

The specializer is a pass over SPIR-V words, not a compiler. Before it exists, `VkSpecializationInfo` gives the same
picture and leaves the work to the driver; on `Prism.CpuDevice` it needs a small change, since SoftGpu keeps the
default of each constant.

Fallback pipelines, pipeline lanes and the native cache of the driver stay as they are: they answer the cost of the
driver, which this design does not change.

## CPU device

`Prism.SoftGpu` runs the new modules without a change, and its checks of undefined operations test the backend for
free. One cost needs a measure: it executes one instruction for a whole vector, and scalar code gives it three or
four. If the goldens get slower than agreed, a pass at the end of the GPU plan packs equal operations on neighbor
lanes again.

Later, `CpuDevice` can run a shader as x64 code, since it is the same source. The lanes of a quad and the barriers of
a workgroup have to advance together, so this is a project of its own.

## Tools

- `swc build` and `swc sema` compile the shaders of a program with it. Errors are those of any Swag source.
- `swc build --shaders-dir DIR` writes one `.spv` for each entry point, for `spirv-val`, RenderDoc and the shader
  statistics of Mesa.
- `--debug` writes the names and the lines in the module.
- An unchanged shader is not compiled again: its key is the IR that its entry point reaches.

## Phases

Each phase leaves `master` working. `ShaderSources` accepts GLSL and `ShaderCode` until phase 5.

| Phase | Content | Done when |
| --- | --- | --- |
| 0. Proof | `cull.comp`, then `taa.comp`, from a branch of the compiler. No API to keep | Both run on SoftGpu and Vulkan, and the gates below are measured |
| 1. Compute | Attributes, `shaderOf`, module `gpu`, buffers, push constants, workgroup memory, atomics, images | The post-processing shaders are ported |
| 2. Graphics | Vertex and fragment stages, varyings, derivatives, `discard` | The debug drawing of Prism (15 files) is ported |
| 3. Materials | Ray queries, task and mesh stages, specializer | `material.glsl` and the forward passes are ported, with every `ShaderKey` of `glsl.renderer.swg` |
| 4. Port | Lights, probes, traced passes, clusters, by folder | No GLSL is left in `prism/src` |
| 5. Removal | The GLSL compiler, its tests, the `glsl...` fields and the preludes | `Prism.Vulkan.Shader.Glsl` is gone |
| 6. Pixel | A GLSL 3.30 writer after the control flow step, or a Vulkan renderer for Pixel | No GLSL source is left in the repository |

Phase 0 decides. Its gates, against the GLSL version of the same shaders:

- the estimated cost that Mesa reports for RADV (`navi31`), as in the measures of the GLSL compiler: at most 3%
  higher;
- the time of the driver to build the pipeline, and of SoftGpu to run the shader;
- the size of the words. The GLSL text of Prism takes 1,009,128 bytes in Swag Scope, and SPIR-V is probably larger
  before compression.

During the port, a test runs the GLSL and the Swag version of a shader on SoftGpu with the same inputs and compares
the results within a tolerance. It goes away with the GLSL version. A shader is ported as it is: its optimizations in
[std.prism.shaders](../../../backlog/std.prism.shaders.md) come before or after, never in the same commit.

`swc` has no shader, so its base does not need to know them. `runtime/gpu.swg` is the exception: it can only use what
the base reads, or `tools/compiler/swc-base.json` needs a new `step`.

## Risks

| Risk | Answer |
| --- | --- |
| A pass of the optimizer moves a derivative or a barrier, and the picture is wrong only on some drivers | The trait `Convergent`, a verifier rule, and tests that look for each forbidden move |
| Drivers handle arrays of `u32` worse than typed blocks | Phase 0 measures it. Typed blocks remain possible, since the backend knows the type of each access |
| The material shader with every feature is slow to specialize or too large | The pass and the ray traversal are generic constants, so that no module holds all of them |
| The port meets the work in progress on the same shaders | One folder at a time, announced on the `sessions` channel |

## Decisions to take

1. **GLSL given by a user of Prism.** `ShaderSources` is public and accepts text at run time. This design drops it: a
   program gives a Swag function, or SPIR-V made elsewhere. A program that has to compile shaders at run time can use
   the module `compiler`.
2. **Where `Gpu` lives.** A module `gpu` lets Pixel use it later. Keeping it in Prism is simpler until phase 6.
3. **Pixel.** A GLSL 3.30 writer keeps OpenGL and old machines. A Vulkan renderer has one path, and is a larger
   project.
4. **Half floats.** Swag has no `f16` and no shader of Prism uses one. A type `f16` would be a change of the language,
   left out here.
