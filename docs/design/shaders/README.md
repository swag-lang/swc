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
5. **The code of a real shader compiler.** A shader written in Swag is never slower than the same one written in GLSL,
   on a GPU or on `Prism.SoftGpu`. This is a condition to replace a shader, not a hope: see
   [Performance](#performance).
6. **The same pictures**, within the tolerance of the goldens.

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
| Vectors and GPU plan | `std/modules/compiler/src/ir` | Types, lane joiner, which passes run, traits of the new operations |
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
| **SPIR-V from the existing IR, with vectors and typed buffers added to it** | Every feature of the language works at once, and the optimizer is there | New types in the IR, and loops have to be found again |

The third one was checked on the current compiler with a small loop over an array of lights: a structure with two
vectors, operators on vectors, a call with an early return, `continue` and `break`. The IR of the optimizer has no
call, no stack variable and no copy of a structure left. Each address is a parameter, or constant data, plus an
offset.

The IR of today is not enough, though. It turns a vector into separate floats and a structure into bytes. The
[measures](#measures) show what this costs, so the device program keeps both.

### Vectors in the IR

`IrType` gets vectors of two, three and four lanes of `F32` and of `I32`, and of `I8` for the result of a comparison.
They only exist in a device program.

- The operations are those of the scalars: `MulF` on an `F32x3` multiplies three lanes. So value numbering, dead code,
  loop invariants and the inliner treat a vector as one value. Four operations are new: `Compose`, `Extract`, `Insert`
  and `Shuffle`. A pass that reads the bits of a constant or the size of a register has to be checked.
- `#[Swag.GpuVector]` marks a structure of two to four fields of the same 32-bit type: `Vector2`, `Vector3`, `Vector4`
  of `Core.Math`, and the integer vectors of `gpu`. In a device program, a value of this type is one register, also as
  a parameter, a result or a field. The program of the CPU ignores the attribute.
- `v.x` is an `Extract`, `v.xy` a `Shuffle`, a literal a `Compose`, and `v.x = a` an `Insert`.

The operators of `Core.Math` compute field by field, as in `Vector3{.x + other.x, .y + other.y, .z + other.z}`. The
*lane joiner* turns a `Compose` of the same operation on the same lanes into one operation on vectors. It runs on each
function as it was written, before the inliner. The shape is then the one of the source, and nothing is searched for
or guessed across a large function. A test counts the instructions of every method of these types, so that a new one
that does not join is seen at once.

### Math for the GPU

`Vector3.length()` tests for NaN and infinity and divides three times, to avoid an overflow. `normalized()` divides
six times. A shader wants `sqrt(dot(v, v))` and `v * inversesqrt(dot(v, v))`.

So `length`, `normalized`, `dot`, `min`, `max`, `clamped`, `lerp`, the products of matrices and the functions of
`Math` have a body for `#cpu == "spirv"`, made of the instructions of the GPU. Their documentation says what they no
longer promise there: a vector whose squared length overflows. This matters more than any pass: it is the largest
difference on a GPU in the measures.

### GPU plan

- It keeps the inliner with other limits, promotion of slots, value numbering, forwarding of loads and stores,
  folding, loop invariants and dead code.
- It leaves out what is shaped for x64: wide loop counters, merged copies, vectorization, constant splitting,
  unrolling and rotation of loops. The IR of the check above had a counter of 64 bits and two floats copied as one
  `I64`.
- Large functions stay calls. Prism measured that inlining all of them costs tens of seconds in the driver, and that
  copying a function with several returns raises the estimated cost of its shaders by 31%
  ([measures](../../../std/modules/prism/src/device/vulkan/api/shader/glsl/README.md#optimization)). A structure
  passed by address and only read becomes values, and a result by address becomes a returned structure.
- It takes over what the optimizer of the GLSL compiler learned on 251 shaders, such as a negation that stays beside
  the branch that uses it.
- `IrTraits` gets `Convergent`, for barriers, derivatives and samples with an implicit level. No pass may move such an
  instruction under another condition, nor merge two of them, nor copy one.

### Operations of the GPU

One operation, `Gpu`, whose `detail` names the function and whose operands are a list, as those of a call. A sample of
a texture gives an `F32x4`. A ray query is a stack slot that only `Gpu` operations use.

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

A `Gpu.Buffer!{T}` is a typed block, `T data[]`, as in GLSL. The operation that gives the address of an element keeps
`T`, and each `Load` and `Store` keeps its type and its constant offset. The backend finds the member of `T` at this
offset and writes the same access chain as a GLSL compiler: one load for a vector, the member of an array by its
index.

The offsets written in the module are those of Swag, so no `std140`, no `std430` and no padding to add by hand. A
`Vector3` that is not on 16 bytes needs `scalarBlockLayout`, which is optional in Vulkan 1.3. On a device without it,
such a load is split.

An access that does not follow `T`, after a cast to other elements, uses a view of the buffer as words. It works, and
`--shader-stats` counts it, because it is slower on SoftGpu.

An index of a table gets `NonUniform` unless it comes from the push constants or from constants. Today `nonuniformEXT`
marks every access of the prelude. `Gpu.uniform(index)` states it where the compiler cannot see it.

### Control flow

SPIR-V wants each loop and each selection to name its merge block. The code of Swag has no `goto`, so its graph is
reducible, and the backend rebuilds the structure from dominance after the optimizer. The passes of the GPU plan keep
the shape of the source: a loop stays one loop with its test at the top.

An exit that crosses several levels needs a variable that tells where to go. `--shader-stats` counts these variables,
and a shader of Prism has none that its GLSL version does not have. Every module of the tests goes through `spirv-val`
when it is installed.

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

## Performance

### Measures

[One compute shader](measures/lights.comp), a loop over lights with a GGX term, was written in the shapes that `swc`
could give. The first four give the same values. All go through `glslang` 15.1 and `spirv-opt -O`. The GPU columns are
what RADV reports for `navi31`, with Mesa 25.2.8 and no card. The last one is the best of 15 runs of 4,096 invocations
by SoftGpu in Release, on Linux with 4 processors.

| Shape of the code | Instructions | Inverse throughput | SoftGpu |
| --- | --- | --- | --- |
| Vectors, typed buffers: what a GLSL compiler writes | 192 | 599 | 14.8 ms |
| Separate floats, typed buffers | 193 | 599 | 22.7 ms |
| Vectors, buffers of `u32` | 192 | 599 | 25.0 to 25.5 ms |
| Separate floats, buffers of `u32`: what the IR of today says | 193 | 599 | 28.7 to 32.0 ms |
| The same, with a counter and addresses of 64 bits | 205 | 647 | Not measured |
| The first line, with `length` and `normalized` as in `Core.Math` | 252 | 795 | 25.4 to 28.3 ms |

- The AMD driver gives the same code for the first four, but for one instruction. `navi10`, `navi21`, `vega10` and `gfx1201` agree for the
  first and the fourth.
- SoftGpu takes twice as long for separate floats and words. Both vectors and typed buffers are needed, and one alone
  does not do it.
- The functions of `Core.Math` cost 33% more on the GPU, and counters of 64 bits 8%.

This is one shader and one family of drivers. Those of Intel and NVIDIA were not measured, which is one more reason to
give them what they get today.

### The rule

Each shader has two references, compiled from its GLSL version: the compiler of Prism, and `glslang` with `spirv-opt
-O`. The Swag version replaces it when all of this holds against the better of the two:

| What | How | Limit |
| --- | --- | --- |
| Instructions, inverse throughput, latency, registers | RADV without a card, for `navi21` and `navi31` | No value more than 1% higher, and no spilled register that the reference does not have |
| Time on a GPU | `bench/render-benchmark`, on the Arc and the RTX that Prism already uses | Within the spread of repeated runs of the reference |
| Time on SoftGpu | The same dispatch or draw, best of several runs | Within the same spread |
| Time of the driver to build the pipeline | With an empty driver cache | Within the same spread |

A shader that misses one keeps its GLSL version until `swc` is fixed. It is not tuned by hand to hide a defect of the
compiler. The GLSL compiler is only removed when every shader has passed.

Afterwards, the statistics of RADV are kept for each shader in the repository and a test compares them, so that a
change of the optimizer that makes a shader slower fails like any other regression. An intended change records them
again.

`Prism.SoftGpu` runs the new modules without a change, and its checks of undefined operations test the backend for
free. Later, `CpuDevice` can run a shader as x64 code, since it is the same source. The lanes of a quad and the
barriers of a workgroup have to advance together, so this is a project of its own.

## Tools

- `swc build` and `swc sema` compile the shaders of a program with it. Errors are those of any Swag source.
- `swc build --shaders-dir DIR` writes one `.spv` for each entry point, for `spirv-val`, RenderDoc and the shader
  statistics of Mesa.
- `swc build --shader-stats` prints, for each entry point, its instructions, the accesses by words, the vectors that
  were taken apart and the variables added for the control flow. A line of the source goes with each, so that the
  cause is found.
- `--debug` writes the names and the lines in the module.
- An unchanged shader is not compiled again: its key is the IR that its entry point reaches.

## Importing GLSL

A converter reads GLSL and writes Swag source. It ports the shaders of Prism first, then brings in shaders found
elsewhere. It follows the importers of Prism (`ISceneImporter`), with one difference: a mesh is ready once it is read,
while this result is source that `swc` has to compile. So a shader is imported while the program is developed, not
when it runs.

### Where it runs

The converter is a module `glsl` that depends on `core` only, and a small program under `tools/` that calls it. `swc`
does not contain it: the compiler has one language to read.

```text
shader.comp --> preprocessor --> tree --> types --> Swag tree --> formatter --> shader.swg, report
```

- **Once** is the normal way. The Swag source is committed, read and changed like any other, and the GLSL is only kept
  as the reference of the [rule](#the-rule).
- **At each build**, for a shader that others maintain. The build runs the program before `swc`, and nobody edits the
  result.
- **At run time**, an application has to contain the module `glsl` and the module `compiler`. This is possible for an
  editor of shaders. Prism never does it by itself.

The input is a list of pieces of text, as Prism assembles its shaders from a prelude and several files, and the macros
that are known. A shared file such as `raytrace.glsl` becomes one shared Swag file, and not a copy in each shader.

### What it reuses

The lexer, the preprocessor and the reader of literals of the GLSL compiler of Prism move to the module `glsl`. Its
parser does not: it writes instructions while it reads, and has no tree. The converter needs a tree with a type on
each expression, because the overloads and the implicit conversions of GLSL have to be written out in Swag. The lexer
also has to keep the comments, which are 4,116 lines of the shaders of Prism.

### What becomes what

| GLSL | Swag |
| --- | --- |
| `layout(local_size_x)`, `main` | `#[Swag.Shader(.Compute), Swag.Workgroup(...)]` on a function with the name of the file |
| Block of push constants, block of storage | Structure, `Gpu.Buffer!{T}` |
| `in` and `out` of a stage | Structure with `ShaderField` |
| `gl_...` | Functions and fields of the module `gpu` |
| Members of a block in `std430` or `std140` | The same offsets: padding fields where Swag would put none, and an `#assert` on `#offsetof` for each member |
| `out` and `inout` (150 parameters in Prism) | Results where there is one `out`, pointers otherwise |
| Global variables that a shader writes (about 67) | One structure of state, passed to the functions that use it |
| `m * v`, `m[i]` | The transform of `Core.Math` for the same bytes, and the row that holds the column `i` |
| Integer `+`, `-`, `*` that may wrap, as in a hash | `#wrap` |
| `precise` | `#[Swag.StrictFloat]` |
| A name that is a keyword of Swag | The same name with a suffix, listed in the report |

### Macros and conditions

This is the hard part: Prism has 205 macros and 458 conditions. A plain preprocessor loses them, and the result would
be one Swag file for each permutation. The converter reads a file with its conditions still in the tree instead.

- A macro whose value is given to the converter is resolved, and its conditions go away.
- Any other condition becomes `#static if` on a field of the [specialization](#permutations), when it surrounds whole
  declarations, statements or members. Each branch is read and typed with the names that exist in it.
- A macro that is a value becomes a constant. A macro with parameters becomes a function, generic when its uses have
  several types.
- A condition that cuts an expression or a statement in two, or a macro that is a piece of syntax, has no equal in
  Swag. The converter does not guess: it resolves it when its value is given, and reports the place otherwise.

### What it promises

The result is readable Swag that `swc` accepts, or a list of the places that a person has to finish, with the file and
the line in the GLSL. It never drops something without a line in the report. A behavior that GLSL leaves undefined,
such as a variable read before it is written, is reported as well.

The original is the best test of the conversion. The same test compares both on SoftGpu, and the [rule](#the-rule)
compares their speed. The converter writes what a person would write, not what is fast: when a converted shader is
slower, `swc` or a body of `Core.Math` is fixed, not the converter.

It reads the GLSL of Vulkan, version 4.50 and later, with the extensions that Prism uses. The GLSL of OpenGL, with its
separate uniforms, comes with Pixel. HLSL and WGSL would be other readers in front of the same Swag writer, and are
not planned. An imported shader keeps the license of its author, and the first comment of the file says where it comes
from.

## Phases

Each phase leaves `master` working. `ShaderSources` accepts GLSL and `ShaderCode` until phase 5.

| Phase | Content | Done when |
| --- | --- | --- |
| 0. Proof | Vectors, lane joiner, typed buffers and SPIR-V, on a branch of the compiler, with the tool that applies the rule. `cull.comp`, `taa.comp`, then `clustercut.comp`, the longest one. No API to keep | The three pass [the rule](#the-rule) |
| 1. Compute | Attributes, `shaderOf`, module `gpu`, buffers, push constants, workgroup memory, atomics, images. The [converter](#importing-glsl), for compute shaders | The post-processing shaders are converted, finished by hand where the report says so, and pass [the rule](#the-rule) |
| 2. Graphics | Vertex and fragment stages, varyings, derivatives, `discard`, in `swc` and in the converter | The debug drawing of Prism (15 files) is ported |
| 3. Materials | Ray queries, task and mesh stages, specializer, in `swc` and in the converter | `material.glsl` and the forward passes are ported, with every `ShaderKey` of `glsl.renderer.swg` |
| 4. Port | Lights, probes, traced passes, clusters, by folder | No GLSL is left in `prism/src` |
| 5. Removal | The GLSL compiler except what moved to the module `glsl`, its tests, the `glsl...` fields and the preludes. The references of the rule become the kept statistics | `Prism.Vulkan.Shader.Glsl` is gone |
| 6. Pixel | A GLSL 3.30 writer after the control flow step, or a Vulkan renderer for Pixel | No GLSL source is left in the repository |

Every phase that ports shaders ends with the rule, not only the first one. If phase 0 cannot meet it, the design stops
there and GLSL stays.

Phase 0 also gives the size of the words. The GLSL text of Prism takes 1,009,128 bytes in Swag Scope, and SPIR-V is
probably larger before compression.

During the port, a test runs the GLSL and the Swag version of a shader on SoftGpu with the same inputs and compares
the results within a tolerance. It goes away with the GLSL version. A shader is ported as it is: its optimizations in
[std.prism.shaders](../../../backlog/std.prism.shaders.md) come before or after, never in the same commit.

`swc` has no shader, so its base does not need to know them. `runtime/gpu.swg` is the exception: it can only use what
the base reads, or `tools/compiler/swc-base.json` needs a new `step`.

## Risks

| Risk | Answer |
| --- | --- |
| A pass of the optimizer moves a derivative or a barrier, and the picture is wrong only on some drivers | The trait `Convergent`, a verifier rule, and tests that look for each forbidden move |
| RADV hides a loss that another driver has | The time on an Arc and an RTX is part of the rule, and the SPIR-V keeps the shape that a GLSL compiler gives |
| A pass takes a vector apart, or an access loses its type | `--shader-stats` counts them, and the kept statistics fail |
| The conditions of a shader do not fit the converter, and porting stays manual | Phase 1 counts the places in the report for the post-processing shaders, before more is built on it |
| A helper of `Core.Math` made for the CPU ends up in a shader | The bodies for the GPU, and a test that counts the instructions of each method |
| The material shader with every feature is slow to specialize or too large | The pass and the ray traversal are generic constants, so that no module holds all of them |
| The port meets the work in progress on the same shaders | One folder at a time, announced on the `sessions` channel |

## Decisions to take

1. **GLSL given by a user of Prism.** `ShaderSources` is public and accepts text at run time. This design drops it: a
   program gives a Swag function, [imported from GLSL](#importing-glsl) if needed, or SPIR-V made elsewhere. A program
   that has to compile shaders at run time can use the modules `glsl` and `compiler`.
2. **Where `Gpu` lives.** A module `gpu` lets Pixel use it later. Keeping it in Prism is simpler until phase 6.
3. **Pixel.** A GLSL 3.30 writer keeps OpenGL and old machines. A Vulkan renderer has one path, and is a larger
   project.
4. **Half floats.** Swag has no `f16` and no shader of Prism uses one. A type `f16` would be a change of the language,
   left out here.
