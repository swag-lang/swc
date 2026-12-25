# Shaders in Swag

Status: proposal. Nothing on this page exists yet, and no backlog entry depends on it.

`swc` learns a second kind of target, SPIR-V, and shaders become ordinary Swag functions. Swag gets what it lacks for
them, starting with vectors. Prism reads other shader languages through codecs, as it reads images and scenes: GLSL is
the first one. A codec turns its text into Swag, and this Swag is what gets compiled. The GLSL compiler of Prism goes
away.

## Goals

1. **One language.** A shader uses the structs, methods, operators, generics, constants and modules of Swag. What the
   language lacks is [added to it](#additions-to-the-language), for all programs and not as a dialect.
2. **One declaration for both sides.** The structure that the CPU fills is the one that the shader reads.
3. **Mistakes are build errors.** `swc sema` checks every shader that a program uses.
4. **One way to SPIR-V.** A Swag shader is compiled with the program, which ships its words. A shader in another
   language goes through a [codec](#shader-codecs), which only turns its text into Swag. The [cooking](#cooking) of
   Prism then compiles this Swag, with the same compiler.
5. **The code of a real shader compiler.** A shader written in Swag is never slower than the same one written in GLSL,
   on a GPU or on `Prism.SoftGpu`. This is a condition to replace a shader, not a hope: see
   [Performance](#performance).
6. **The same pictures**, within the tolerance of the goldens.

It does not aim at other targets than Vulkan in the first version, nor at bit-identical results between the GLSL
shaders and their replacements.

## What exists today

| Part | Size | Fate |
| --- | --- | --- |
| GLSL sources of Prism | 136 files, 27,333 lines | Read by the codec, then saved as Swag |
| GLSL compiler of Prism, `device/vulkan/api/shader/glsl` | 27,161 lines, of which about 9,300 optimize and write SPIR-V | Its lexer and preprocessor go to the codec, the rest is removed |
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
    viewport:       f32x4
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
    position: f32x4
    local:    f32x2
    #[Swag.ShaderField(.Flat)]
    color:    f32x4
}

#[Swag.Shader(.Vertex)]
func pointVertex(push: DebugPush)->PointVaryings { ... }

#[Swag.Shader(.Fragment)]
func pointFragment(input: PointVaryings, push: DebugPush)->f32x4 { ... }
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
- **Matrices.** `Matrix4x4` transforms row vectors and is stored by rows. GLSL reads the same bytes by columns and
  transforms column vectors. The data does not change; `m * v` in GLSL becomes the transform of `v` by `m` of
  `Core.Math`.
- **Global variables.** `groupshared var` is shared by a workgroup. `tls var`, one copy for each thread on a CPU, is
  one copy for each invocation on a GPU. A plain `var` can only be read.
- **Floats.** A product and a sum may be fused, as in GLSL. `#[Swag.StrictFloat]`, on a function or a block, replaces
  `precise`: its operations get `NoContraction`.

### Additions to the language

Something enters the language when a library cannot say it well: it needs its own spelling, its own type or its own
check. It must also mean something on a CPU, so that a function used by a shader can still be called by a `#test`. The
rest stays functions of the module `gpu`: textures, derivatives, ray queries, the values of a stage.

| Addition | What it says | On a CPU |
| --- | --- | --- |
| `f32x2` to `f32x4`, and the same for `s32`, `u32` and `bool` | A vector of two to four lanes, with the operators of its lanes | The same, computed in a vector register |
| `v.xy`, `v.zyx`, `v.rgb` | Any choice of lanes. It can be written when no lane comes twice | The same |
| `Swag.min`, `Swag.sqrt` and the like on vectors; `Swag.vecDot`, `vecCross`, `vecLength`, `vecNormalized` | One instruction of the GPU each | The plain formula |
| `groupshared var` | Memory of a workgroup, beside the `tls var` that exists | One copy for the group that runs |
| `f16` and `f16x2` to `f16x4` | Half floats. Last, since no shader of Prism uses one | Conversions of the processor |

Vectors are the one that matters most.

- `f32x3` has the size and the alignment of three `f32`, 12 and 4 bytes. It can thus be a field of a structure that
  both sides read, and a cast to or from `Core.Math.Vector3` costs nothing. A `#simd` array stays what it is: a
  register of 16 or 32 bytes, aligned as such, for code that is written for a processor.
- `v + w`, `v * 2.0` and `v < w` work by lane, and the last one gives a `bool` vector. Integer lanes wrap, as those of
  `#simd`. A literal is `f32x3{1, 2, 3}`, and `f32x4{color, 1}` joins what it is given.
- The compiler knows the vector from the source to SPIR-V. Nothing has to be found again in separate floats, and no
  attribute has to mark a structure.
- `Vector3` of `Core.Math` stays as it is, with its protection against overflow. `length()` tests for NaN and infinity
  and divides three times, and `normalized()` six times. `vecLength` is `sqrt(dot(v, v))`. The [measures](#measures)
  give the difference: it is the largest one on a GPU. A shader can still call `Core.Math`, and pays for it.

Each spelling also changes the reference, the formatter and the lexer of the editor. The names are not used today in
the sources of the repository, except in text.

### What a shader cannot do

An error names what is refused, where, and the calls that lead there:

- allocate, fail with an error, use the context, a string at run time, an `any`, an interface, or the address of a
  function;
- call itself, directly or not;
- write a global variable that is neither `groupshared` nor `tls`;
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
| Vectors, swizzles, `groupshared` | `std/modules/compiler/src/syntax`, `semantic` and `backend/x64` | The language, for every target |
| Attributes, `shaderOf`, GPU intrinsics | `runtime/gpu.swg` | What the compiler implements |
| Module `gpu` | `std/modules/gpu` | Bindless handles, textures, atomics, ray queries. Depends on `core` only |
| Device program | `std/modules/compiler/src/semantic` | Lowering for the GPU, and the refusals above |
| Vectors and GPU plan | `std/modules/compiler/src/ir` | Types, which passes run, traits of the new operations |
| SPIR-V backend | `std/modules/compiler/src/backend/spirv` | Addresses, control flow, types, writer |
| Shader codecs | `std/modules/prism/src/shader`, one folder for each | Registry, GLSL codec. From text to Swag text, nothing else |
| Cooker of Swag shaders | `std/modules/prism/src/device/vulkan`, with `ShaderCache` | From Swag text to SPIR-V, through the module `compiler` |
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

`IrType` gets the vectors of the language: two, three and four lanes of `F32` and of `I32`, and of `I8` for `bool`.

The operations are those of the scalars: `MulF` on an `F32x3` multiplies three lanes. So value numbering, dead code,
loop invariants and the inliner treat a vector as one value. Four operations are new: `Compose`, `Extract`, `Insert`
and `Shuffle`. A pass that reads the bits of a constant or the size of a register has to be checked. A vector may be a
parameter or a result of a function.

For x64, a step before the machine code gives them the registers of 16 bytes that the backend already has for `V128`.
Reading an `f32x3` in memory never reads the four bytes that follow it.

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
`f32x3` that is not on 16 bytes needs `scalarBlockLayout`, which is optional in Vulkan 1.3. On a device without it,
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
func shadeMaterial!{Pass: ShadingPass}(input: SurfaceVaryings, push: DrawPush, #[Swag.Specialize] key: ShaderKey)->f32x4
{
    var normal = Swag.vecNormalized(input.normal)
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
| The first line, by the GLSL compiler of Prism | 191 | 595 | Not measured |
| The first line, with `length` and `normalized` as in `Core.Math` | 252 | 795 | 25.4 to 28.3 ms |

- The AMD driver gives the same code for the first four, but for one instruction. `navi10`, `navi21`, `vega10` and
  `gfx1201` agree for the first and the fourth.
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
| Time to cook a shader, codec included | In the program, once warm | To set in phase 0, see [the cost](#the-cost-of-a-cook) |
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
- `prism.shader.save input: output:` writes the Swag of a shader that a codec reads. It is an operation of
  `Core.Commands`, and calls the same function as a program does.

## Shader codecs

Prism reads a scene through `ISceneImporter`, whatever its format. It reads a shader in the same way:

```swag
// Turns the text of one shader language into Swag.
public interface IShaderCodec
{
    // Names the language, its extensions and its version.
    mtd format()->ShaderFormat

    // Tells whether `text` is in this language, when nothing else says it.
    mtd matches(text: string)->bool

    // Writes the Swag source of one shader.
    mtd decode(source: ShaderText, options: ShaderDecodeOptions)->SwagShader fail
}

Prism.Shader.registerCodec!{GlslCodec}()     // GLSL to Swag.
Prism.Shader.registerCooker()                // Swag to SPIR-V, with the compiler.
```

```text
            codec, on the fly             cooking
GLSL text ---------------------> Swag text ---------> SPIR-V --> tiers of the cache --> driver
                                     |
                                     +--> saved as shader.swg, if asked
```

- `ShaderSources` takes, for each stage, a `ShaderCode` made by `shaderOf` or a text and its language. Swag is one of
  these languages, and has no codec: its text goes straight to the cooking.
- The codec works in memory, each time a shader has to be cooked. It reads no cache and writes none, calls no compiler
  and does not know SPIR-V.
- A `SwagShader` holds the text, the place in the original of each of its lines, and notes on what a reader should
  know. The text is what gets compiled, so what is saved for a permutation is what ran. An error of `swc` in it is
  shown at the line of the GLSL.
- HLSL, WGSL and others are other codecs later. Each one only writes Swag, and the cooking does not change.

### Cooking

`ShaderCache` already cooks a shader as any other asset: `find` looks it up in the tiers without ever compiling,
`cook` compiles what no tier holds, on a pipeline lane, while a frame draws with the fallback. All this stays. Only
what the cooker does changes: it takes the Swag text, from the codec or from the program, and gives it to the module
`compiler`, where it calls the GLSL compiler today.

- **The key** hashes the text that the program gives, its macros, the options, the version of the codec and the
  identity of the compiler. A shader that a tier holds then runs neither the codec nor the compiler, and `find` stays
  a few small reads. A new version of the codec cooks its shaders again.
- **A baked set** is made and shipped as now. A program that has one opens its cache with `compile` off and needs no
  compiler.
- **The cooker holds the compiler, not the codec.** The two are registered apart. A program whose shaders are all Swag
  functions, or all baked, does not register the cooker and is not larger. One that cooks contains the module
  `compiler`, which depends on `core` only. This works today: on `master` at a6524087, a program of 5.4 MB on Linux
  takes a text to optimized IR.
- **It needs no source on the disk.** The computer of a user has no `std`. The Swag of a codec uses the vectors of the
  language, the module `gpu` and the matrices of `Core.Math`, whose sources are included in Prism. They are parsed and
  checked once, and `startImports` and `startOwn` of `Lowering` already separate imports from the shader. This is a
  second reason to have vectors in the language: the rest of `Core` does not have to come along.
- **It is not a sandbox.** The device program refuses what a shader cannot do, and nothing of the shader runs at
  compile time. The shader is still one that the program chose to load.

### The cost of a cook

| What, in the same process | First | Next ones |
| --- | --- | --- |
| GLSL compiler of Prism, text to SPIR-V, on the shader of the [measures](#measures) (73 lines) | 424 us | 106 to 140 us |
| `swc`, Swag text to optimized IR, on a loop over lights of 64 lines | 1.2 to 1.3 ms | 0.60 to 0.89 ms |

The two shaders are not the same, and the second line has neither the codec nor the writing of SPIR-V. So a cook
starts about five times slower than today. It is paid once for each shader and permutation, on a lane, and never with
a baked set. What it makes longer is the first launch without one. A shader saved as Swag leaves the cooking: the
program ships one module and [specializes](#permutations) it. Phase 0 measures the three shaders and sets the limit of
the rule.

### The GLSL codec

The lexer, the preprocessor and the reader of literals of the GLSL compiler of Prism move into it. Its parser does
not: it writes instructions while it reads, and has no tree. The codec needs a tree with a type on each expression,
because the overloads and the implicit conversions of GLSL have to be written out in Swag.

| GLSL | Swag |
| --- | --- |
| `layout(local_size_x)`, `main` | `#[Swag.Shader(.Compute), Swag.Workgroup(...)]` on a function with the name of the file |
| `vec3`, `uvec2`, `v.yx`, `dot`, `normalize` | `f32x3`, `u32x2`, `v.yx`, `Swag.vecDot`, `Swag.vecNormalized` |
| Block of push constants, block of storage | Structure, `Gpu.Buffer!{T}` |
| `in` and `out` of a stage | Structure with `ShaderField` |
| `shared`, global variable that a shader writes (about 67) | `groupshared var`, `tls var` |
| `gl_...` | Functions and fields of the module `gpu` |
| Members of a block in `std430` or `std140` | The same offsets: padding fields where Swag would put none, and an `#assert` on `#offsetof` for each member |
| `out` and `inout` (150 parameters in Prism) | Results where there is one `out`, pointers otherwise |
| `m * v`, `m[i]` | The transform for the same bytes, and the row that holds the column `i` |
| Integer `+`, `-`, `*` on scalars that may wrap, as in a hash | `#wrap` |
| `precise` | `#[Swag.StrictFloat]` |
| A name that is a keyword of Swag | The same name with a suffix |

The input is a list of pieces of text and the values of the macros, as Prism assembles its shaders today. It reads the
GLSL of Vulkan, version 4.50 and later, with the extensions that Prism uses. What it does not know is an error at its
line, never something left out in silence.

### Saving the Swag

`Prism.Shader.toSwag(source, options)` gives the text, and `prism.shader.save` writes it to a file. This is how a
shader is converted for good: the file joins the sources of the program, is formatted as they are, and the GLSL goes.

Compiling and saving want different things from the preprocessor. When a shader is compiled, every macro has a value:
the conditions are resolved, and the Swag is the one of this permutation. When it is saved, this would give one file
for each permutation, and Prism has 205 macros and 458 conditions. `keepConditions` then reads the file with its
conditions still in the tree.

- A condition around whole declarations, statements or members becomes `#static if` on a generic constant of the
  shader. Each branch is read and typed with the names that exist in it. A person then moves to the
  [specialization](#permutations) what the scene decides, so that one module serves all the permutations.
- A macro that is a value becomes a constant. A macro with parameters becomes a function, generic when its uses have
  several types.
- A condition that cuts an expression in two, or a macro that is a piece of syntax, has no equal in Swag. It is
  resolved with the value given, and noted for a person to look at.
- A file that several shaders share, such as `raytrace.glsl`, becomes one shared Swag file.
- The comments are kept: 4,116 lines in the shaders of Prism. The first one says where the file comes from, and the
  license of its author stays.

The codec writes what a person would write, not what is fast. When a shader is slower than its original, `swc` is
fixed, not the codec.

## Phases

Each phase leaves `master` working. The GLSL compiler of Prism stays beside the codec until phase 5.

| Phase | Content | Done when |
| --- | --- | --- |
| 0. Proof | Vectors in the IR and in the language, typed buffers and SPIR-V, on a branch of the compiler, with the tool that applies the rule. `cull.comp`, `taa.comp`, then `clustercut.comp`, the longest one, written by hand. No API to keep | The three pass [the rule](#the-rule), and the time to compile them in a program is known |
| 1. Language and compute | Vectors, swizzles and `groupshared` for every target, with the reference. Attributes, `shaderOf`, module `gpu`, buffers, push constants, atomics, images | A shader and a `#test` share a function, and the three shaders of phase 0 are on `master` |
| 2. GLSL codec | `IShaderCodec` and the GLSL codec for compute shaders, the cooker of Swag shaders, saving | Every compute shader of Prism without ray queries goes through the codec in the tests and passes [the rule](#the-rule) |
| 3. Graphics | Vertex and fragment stages, varyings, derivatives, `discard`, in `swc` and in the codec | The same for the debug drawing of Prism (15 files) |
| 4. Materials | Ray queries, task and mesh stages, specializer, in `swc` and in the codec | The same for all the other shaders, with every `ShaderKey` of `glsl.renderer.swg` |
| 5. Switch | `ShaderCache` cooks GLSL through the codec. The old compiler, its tests and the preludes go. The references of the rule become the kept statistics | `Prism.Vulkan.Shader.Glsl` is gone |
| 6. Port | The shaders are saved as Swag, read again by a person, and share their structures with the renderer, by folder | No GLSL is left in `prism/src`, only in the tests of the codec |
| 7. Pixel | A GLSL 3.30 writer after the control flow step, or a Vulkan renderer for Pixel | No GLSL source is left in Pixel |

The codec makes the 136 files of Prism the tests of `swc` long before anyone ports them, and the old compiler can go
without waiting for the port.

Phases 0 to 6 end with the rule, not only the first one. If phase 0 cannot meet it, the design stops there and GLSL
stays.

Phase 0 also gives the size of the words. The GLSL text of Prism takes 1,009,128 bytes in Swag Scope, and SPIR-V is
probably larger before compression.

Until phase 5, a test runs what the old compiler and the codec make of a shader on SoftGpu, with the same inputs, and
compares the results within a tolerance. In phase 6, it compares the GLSL and the saved Swag. A shader is ported as it
is: its optimizations in [std.prism.shaders](../../../backlog/std.prism.shaders.md) come before or after, never in the
same commit.

`swc` has no shader, so its base does not need to know them. `runtime/gpu.swg` is the exception: it can only use what
the base reads, or `tools/compiler/swc-base.json` needs a new `step`.

## Risks

| Risk | Answer |
| --- | --- |
| A pass of the optimizer moves a derivative or a barrier, and the picture is wrong only on some drivers | The trait `Convergent`, a verifier rule, and tests that look for each forbidden move |
| RADV hides a loss that another driver has | The time on an Arc and an RTX is part of the rule, and the SPIR-V keeps the shape that a GLSL compiler gives |
| A pass takes a vector apart, or an access loses its type | `--shader-stats` counts them, and the kept statistics fail |
| Cooking is too slow for a first launch | Measured in phase 0, with a limit in the rule. A baked set avoids it, and a shader saved as Swag is not cooked |
| A change of the compiler breaks the program that contains it | The tests of Prism compile every shader through the codec with the compiler of the same commit |
| The saved Swag is hard to read | Phase 2 saves the post-processing shaders, and a person judges them before the codec grows |
| The new vectors slow down or grow the compiler for programs without a shader | Its time and its benchmarks are compared before and after phase 1 |
| A helper of `Core.Math` made for the CPU ends up in a shader | `--shader-stats` shows the instructions, and `Swag.vecLength` and the others are there |
| The material shader with every feature is slow to specialize or too large | The pass and the ray traversal are generic constants, so that no module holds all of them |
| The port meets the work in progress on the same shaders | One folder at a time, announced on the `sessions` channel |

## Decisions to take

1. **Names of the vectors.** `f32x3` is short and new. `#simd [3] f32` would extend what exists, but it is long for
   shaders, and `#simd` aligns to 16 bytes.
2. **`Core.Math.Vector3`.** It stays a structure of its own here, one cast away. Making it another name of `f32x3`
   would leave one vector in Swag, and would change `length()` or every program that relies on its protection.
3. **What is registered by default.** Prism registers its scene importers by itself, and could do so for the GLSL
   codec, which is small. Doing so for the cooker would put the compiler in every program, so this design asks for one
   line.
4. **Where `Gpu` lives.** A module `gpu` lets Pixel use it later. Keeping it in Prism is simpler until phase 7.
5. **Pixel.** A GLSL 3.30 writer keeps OpenGL and old machines. A Vulkan renderer has one path, and is a larger
   project.
