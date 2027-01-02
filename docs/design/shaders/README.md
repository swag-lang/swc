# Shaders in Swag

Status: `swc` compiles shaders, and Prism has no other language. Its GLSL and the compiler that it had for it are gone.

`swc` has a second kind of target, SPIR-V, and shaders are ordinary Swag functions. Swag got what it lacked for them,
starting with vectors. Prism holds the compiler as a module and compiles each variant of a shader when it needs it. The
measures below that name the GLSL compiler of Prism were made while both languages were there, to be compared.

## Goals

1. **One language.** A shader uses the structs, methods, operators, generics, constants and modules of Swag. What the
   language lacks is [added to it](#additions-to-the-language), for all programs and not as a dialect.
2. **One declaration for both sides.** The structure that the CPU fills is the one that the shader reads.
3. **Mistakes are build errors.** `swc sema` checks every shader that a program uses.
4. **One way to SPIR-V.** A program can ship the words of a shader that it knows when it is built. Prism compiles the
   others while it runs, with the same compiler: see [Cooking](#cooking).
5. **The code of a real shader compiler.** A shader written in Swag is never slower than the same one written in GLSL,
   on a GPU or on `Gpu.SoftGpu`. This is a condition to replace a shader, not a hope: see
   [Performance](#performance).
6. **The same pictures**, within the tolerance of the goldens.

It does not aim at other targets than Vulkan in the first version.

## What it replaced

| Part | Size | Fate |
| --- | --- | --- |
| GLSL sources of Prism | 136 files, 27,333 lines | Written again in Swag, then removed |
| GLSL compiler of Prism | 27,161 lines, of which about 9,300 optimized and wrote SPIR-V | Removed |
| Reflection, layout, remap and cook around it | about 1,060 lines, with a public API | The reflection and the layout stay, the rest is removed |
| GLSL 3.30 sources of Pixel | 15 files, 966 lines | Replaced by [One GPU layer](../gpu/README.md) |

The GLSL had about 440 conditions of the preprocessor, and 60 structures of push constants that were often written twice, in Swag and
in GLSL, where nothing checked that the two agreed. A material permutation is a 64-bit `ShaderKey` found when a model is
opened, so the set of permutations is not known when the program is built.

## What a shader looks like

The samples show the shape of a shader. The files of Prism are the working examples.

```swag
using Swag, Core.Math, Prism

// Filled by the renderer, read by the shader. `ShaderBuffer` comes from Prism: a bindless index of four bytes.
struct CullPush
{
    viewProjection: Matrix4x4
    viewport:       F32x4
    bounds:         ShaderBuffer!{BlockBounds}
    arguments:      ShaderBuffer!{DrawArguments}
    blockCount:     u32
    firstArgument:  u32
}

#[Swag.Shader.Compute(64)]
func cullBlocks(push: CullPush)
{
    let index = Shader.globalInvocationId().x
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
    #[Swag.Shader.Position]
    position: F32x4
    local:    F32x2
    #[Swag.Shader.Flat]
    color:    F32x4
}

#[Swag.Shader.Vertex]
func pointVertex(push: DebugPush)->PointVaryings { ... }

#[Swag.Shader.Fragment]
func pointFragment(input: PointVaryings, push: DebugPush)->F32x4 { ... }
```

The program names the functions, not their text:

```swag
let sources = ShaderSources{name: "points", vertex: Swag.shaderOf(pointVertex), fragment: Swag.shaderOf(pointFragment)}
```

A stage of Prism is a `StageSource`, to which such a function and a text both convert. A function brings its SPIR-V, so
the device neither compiles it nor looks it up in a tier, and it does not copy the words. The stage, the workgroup and
the size of the push constants come with it: the pipeline checks the first, `CommandList.dispatchInvocations` rounds by
the second, and the third is the default of `pushConstantBytes`. The devices read the name of the entry point in the
module. A pipeline prepared ahead is found again by the content of the words, not by their address. A program or a
script writes its shaders this way. Prism itself keeps its texts, because a scene decides their variants: see
[Permutations](#permutations).

### Rules of the surface

- **Entry points.** A stage attribute such as `Swag.Shader.Compute` marks a function the GPU starts. Any other function is usable from a shader when
  its code is, so a lighting formula is written once, called by a shader and by a `#test`.
- **Task and mesh.** What these stages give is behind parameters that are pointers: `payload: *T` for a task, then
  `payload: *const T`, `vertices: *[N] V`, `triangles: *[M] #simd [3] u32` and `primitives: *[M] P` for a mesh. The type
  gives the limits that SPIR-V declares, so no attribute repeats them. `Shader.emitMeshTasks` and `Shader.setMeshOutputs` tell
  how many there are.
- **Parameters.** Without them, an entry point has at most three. The one marked `#[Swag.Shader.Specialize]` is its
  [specialization](#permutations). The one whose structure has a stage field attribute, or that is marked
  `#[Swag.Shader.StageInput]`, is what the previous stage gives. The remaining one is the push constants.
- **`Swag.shaderOf(f)`** is the address of a constant of type `Swag.ShaderCode`: the words, the stage, the
  workgroup, and the sizes of the push constants and of the specialization. The words tell the rest, such as the
  locations of the inputs and the features that the code needs, and the reflection of Prism already reads them. It asks
  for the compilation of `f`, as a call asks for the one of a generic function. All of them are compiled together once
  the program is checked, so what runs at compile time cannot read the words.
- **Values of the stage** are functions of `Swag.Shader`: `Shader.globalInvocationId()`, `Shader.fragmentPosition()`,
  `Shader.dFdx(v)`. One used in a stage that does not have it is an error, with the path of calls from the entry point.
- **Matrices.** `Matrix4x4` transforms row vectors and is stored by rows. GLSL reads the same bytes by columns and
  transforms column vectors. The data does not change; `m * v` in GLSL becomes the transform of `v` by `m` of
  `Core.Math`.
- **Positions.** `.StrictPosition` is the `invariant` of GLSL. A strict transform that calls `Swag.fusedMulAdd` costs
  nothing more than the free one, and both passes over a geometry then find the same bits.
- **Points.** `.PointSize` is the side of the square that a pipeline of points draws around a vertex. The tiles of the
  visibility buffer are such squares: over a tile of 8 by 8 pixels, two triangles shade 80 pixels for 64.
- **Global variables.** `groupshared var` is shared by a workgroup. `tls var`, one copy for each thread on a CPU, is
  one copy for each invocation on a GPU. The optimizer makes a local variable of it once every call is expanded, so its
  numbers are in registers. A plain `var` can only be read.
- **Floats.** A product and a sum may be fused, as in GLSL, and a sum may change its order. `#[Swag.StrictFloat]`, on a function or a block, replaces
  `precise`: its operations get `NoContraction`, on numbers and on lanes. A block only covers what it holds, and a
  function also covers the calls that it makes.

### Linking graphics stages

Use `Swag.Shader.link(vertex, fragment)` to build a pair from two named shader entries. It checks
that each fragment input has a matching vertex output at its assigned location, with compatible
scalar kind, bit width, lane count and array length. The fragment must use valid interpolation.
The two stage structs can use different field names, and the vertex may expose additional outputs.
`Swag.Shader.link!{Push}` also checks the fragment push type and any push type the vertex declares.

A linked pair can be assigned to `Gpu.PipelineDesc.shaders` or passed to `canvas.drawCode`.
The named fullscreen `canvas.draw(fragment, push)` uses the same checks against its cover vertex.
Dynamic `Gpu.ShaderSources` still validate known stage records when resolving the pipeline.

### Additions to the language

Something enters the language when a library cannot say it well: it needs its own spelling, its own type or its own
check. It must also mean something on a CPU, so that a function used by a shader can still be called by a `#test`. The
rest is [functions](#what-only-a-gpu-has): textures, derivatives, ray queries, the values of a stage.

| Addition | What it says | On a CPU |
| --- | --- | --- |
| `#simd [2] f32` and `#simd [3] f32`, and the same for `s32` and `u32` | The `#simd` vectors that were missing, beside `#simd [4] f32` | Two or three lanes, computed one by one |
| `v.xy`, `v.zyx`, `v.rgb` | Any choice of lanes. It can be written when no lane comes twice | The same |
| `Swag.min`, `Swag.sqrt` and the like on vectors; `Swag.vecDot`, `vecCross`, `vecLength`, `vecNormalized` | One instruction of the GPU each | The plain formula |
| `groupshared var` | Memory of a workgroup, beside the `tls var` that exists | One copy for each thread, as `tls var` |
| `f16`, and `#simd` vectors of it | Half floats. Last, since no shader of Prism uses one | Conversions of the processor |

Vectors are the one that matters most, and they are the `#simd` vectors that the language has, extended to two and
three lanes of 32 bits. A shader has no vector type of its own, so what is written once works on both sides. This
document writes them through the aliases of `Core.Math.Simd`: `F32x3` is `#simd [3] f32`.

- `#simd [3] f32` has the size and the alignment of three `f32`, 12 and 4 bytes. It can thus be a field of a structure
  that both sides read, and a cast to or from `Core.Math.Vector3` costs nothing. The shapes of 16 and 32 bytes keep
  their alignment of 16.
- `v + w`, `v * 2.0` and `v < w` work by lane. The last one gives a mask, a `u32` vector whose lanes are all ones where
  the comparison holds, as `#simd` always did: `Swag.vecSelect`, `vecAny` and `vecAll` read it. The backend of SPIR-V
  keeps the comparison as the `bool` vector that a GPU expects, and makes the numbers only when something reads them.
- Integer lanes wrap. A literal is `[1, 2, 3]`, and `[color, 1]` joins what it is given.
- The compiler knows the vector from the source to SPIR-V. Nothing has to be found again in separate floats, and no
  attribute has to mark a structure.
- `Vector3` of `Core.Math` stays as it is, with its protection against overflow. `length()` tests for NaN and infinity
  and divides three times, and `normalized()` six times. `vecLength` is `sqrt(dot(v, v))`. The [measures](#measures)
  give the difference: it is the largest one on a GPU. A shader can still call `Core.Math`, and pays for it.

The vectors add no word and no syntax, only shapes, the names of the lanes and four functions. The other additions also
change the reference, the formatter and the lexer of the editor.

### What only a GPU has

The functions of `Swag.Shader` are declared in `runtime/gpu.swg` and implemented by the compiler, as `Swag.sqrt` is.
There is no module to import. They cover what no Swag code can compute: the values of a stage, derivatives, the access
to a resource, samples of a texture, atomics, barriers and ray queries.

A resource is named by its descriptor set, its binding and its index in a table. The first two are constants:

```swag
let hits   = Shader.buffer!{Hit}(0, 2, push.hits)               // Address of the first element, `T data[]` in SPIR-V.
let bounds = Shader.readBuffer!{BlockBounds}(0, 2, index)     // The same for one that nothing writes during the dispatch.
let shared = Shader.coherentBuffer!{u32}(0, 2, push.cache)      // The same for one where invocations see each other write.
let color  = Shader.sampleLevel(Shader.texture2D(0, 0, texture), Shader.sampler(0, 1, sampler), uv, 0)
let target = Shader.image2D(0, 3, push.target, .Rgba16F)          // The format is a constant too
Shader.store(target, id, color)
```

`Shader.image2DArray` uses an `(x, y, layer)` coordinate local to a storage array view.
`Shader.extent` returns the view's width, height and layer count. Use the same `load` and
`store` calls as for a 2D image. `Swag.Shader.Resource.dimension` records the view dimension
for these accesses in the compiled manifest. Manually described resources default to `Unknown`.

`readBuffer` is `readonly` in GLSL and a shader resource view in DirectX. It is a promise about the memory, which the
compiler cannot find by itself as soon as the shader writes in the same table: the driver then reads with scalar
instructions what is the same for all the invocations. `cull.comp` loses 18 instructions of 395 to it.

`coherentBuffer` is `coherent` in GLSL and `globallycoherent` in DirectX. A cache that the invocations fill together
needs it: without it, a device can keep an old copy of a value that another invocation has replaced.

Atomics such as `Shader.atomicAdd` take the address of a number in a buffer or in a `groupshared` variable. They say
nothing about the rest of the memory, as in GLSL: `Shader.memoryBarrier(.Buffer | .Workgroup)` orders the memories that it
names, and `Shader.workgroupBarrier()` waits for the workgroup.

The compiler thus knows Vulkan and not Prism. Which table holds what is a choice of Prism, which wraps it in handles
of a few lines: `ShaderBuffer!{T}`, `ShaderTexture2D`. Another renderer writes its own, and so do the tests of the
compiler.

A function that calls a `Swag.Shader` intrinsic does not run on a CPU: outside a shader, the call is an error.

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
| Attributes, `shaderOf`, `Swag.Shader` | `runtime/gpu.swg` | Declarations of what the compiler implements |
| Shaders of Prism | `std/modules/prism/src`, in the `shaders` folder of what uses them | `Shading`: the vectors and the tables of Prism in `device/shaders/common.swg`, then one file for each shader |
| Device program | `std/modules/compiler/src/semantic` | Lowering for the GPU, and the refusals above |
| Vectors and GPU plan | `std/modules/compiler/src/ir` | Types, which passes run, traits of the new operations |
| SPIR-V backend | `std/modules/compiler/src/backend/spirv` | Addresses, control flow, types, writer |
| Compiler of texts | `std/modules/compiler/src/driver/shadertext.swg` | `Driver.ShaderText`: a shader from its sources, its name and its generic arguments, in the process that asks |
| Cooker of Swag shaders | `std/modules/prism/src/swagshader.swg` and `src/renderer/cook/stagecompiler.swg`, with `ShaderCache` | From the text of a stage to SPIR-V, through the module `compiler` |

### Device program

The semantic layer lowers the tree straight to IR, and a target changes what it finds: `#arch`, `#static if`, the
meaning of `Math.sin`. So the shaders of a program are lowered as a second program, with the same trees, as
`module.swg` already is. Everything in it is compiled only when an entry point reaches it, as in an imported module.
The host program gets the words in its data. A program without `shaderOf` pays nothing.

`#arch` is `.SpirV` there. A module can then give another body to a function; the runtime does it for `Math.sin` and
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

`IrType` gets the vectors of the language: two, three and four lanes of `F32` and of `I32`, masks being vectors of `I32`.

The operations are those of the scalars, under one operation, `Each`, whose `detail` names the one that each lane gets:
`Each.F32x3 MulF` multiplies three lanes. The passes that look for a scalar `MulF` thus never meet a vector, while value
numbering, dead code and the inliner treat it as one value. Four operations handle the lanes: `Spread`, `Extract`,
`Insert` and `Shuffle`. `Compute` names a function of a device on values, such as a cross product or the index of the
invocation.

Only a device has these types. On x64, `#simd [3] f32` is lowered to the registers of 16 bytes that the backend already
has, and reading one in memory never reads the four bytes that follow it. `CodeTarget`, in `ir/target.swg`, says for each
architecture whether its registers have lanes and whether it is a device, so a new backend states it in one place.

### GPU plan

- It keeps the inliner with other limits, promotion of slots, value numbering, forwarding of loads and stores,
  folding, loop invariants and dead code.
- Cheap tests joined by `and` and `or` are computed as one truth value, and a choice between two numbers is a
  selection, since the invocations of a group often go through both ways.
- A structure on the stack gives a variable of its own to each member when an index known at run time reaches one of its
  arrays. Only this array stays in memory, as the global variables of a GLSL shader would.
- A loop of few turns is written once for each, up to 1,024 instructions, with its choices and its reads of textures.
  The limits of x64 stop at 96 for a loop with a choice, and gave the occlusion test of `clustercut.comp` 39% more latency
  than its references.
- What an early return or a `break` skips goes to the other side of its choice, and a flag tells whether to run it when
  both sides can go on. The usual form, a `switch` that is left early, becomes a loop in Mesa: a copied function with a
  `return` in its loop then had 6.5 times the latency.
- A loop is rotated only when its first test is known. The guard that another loop would need costs 5 instructions to
  `lights.comp`.
- What does not change in a loop leaves it: `lights.comp` gains 11% of inverse throughput on `navi31` and 12% on
  `navi21`.
- A loop of 256 operations or more keeps its computations, except its reads of memory: a register held during all of its
  turns costs more. With 512, the opaque variants took 72 registers for 60 on `navi31`.
- The key of a variant and the default values of a structure are constants, which it reads before the shader runs. The
  branches that a key leaves out are gone from the module: the opaque variant goes from 410 KB to 27 KB, and compiles in
  179 ms instead of 295.
- Each `and` and `or` ends in one block that chooses by one truth value. As jumps, several of them reach the same block,
  which nested choices can only say with one more test: `taa.comp` had 12 of them, and 2.4 times the latency.
- The reads of textures that do not wait for one another are put side by side. The driver does it only when that costs
  no register: `taa.comp` loses 6% of latency to it on `navi31`, for 4% of inverse throughput. A group holds four
  reads. With eight, the opaque variants that have shadows took 192 registers for 108 on `navi31`, and spilled more on Intel.
- A loop is unrolled when its turns take 512 operations or less. Above that, the driver decides: it unrolls what its
  registers allow. RADV finds the same code, and the compiler of Mesa for Intel spills 5,300 registers instead of 11,300.
- A branch of 14 operations or less, that chooses 8 lanes or less, runs without a jump and ends in a selection. Each lane
  counts, and a sine, a logarithm or a length counts for four. On `navi31`, `cullSlots` loses 14% of latency to it.
- A read of a texture never runs for a choice that does not need it.
- The terms of a sum change their order: what is not a product comes first, then each product goes with one operation.
- A product that is only added to something is written as `Fma` when the sum starts with something else than a product,
  or when every invocation finds the same number. A driver moves the start of such a sum to its end, which costs one more
  operation, and misses the products that read three scalar registers. It finds the other ones, and chooses better.
- A vector that a loop fills again at each turn starts from its first lane, not from what it held before, and goes out of the
  loop when its lanes do. The fog of `textures` gains 8% of inverse throughput on `navi31` and 10% on `navi21`.
- It leaves out what is shaped for x64: wide loop counters, merged copies, vectorization and constant splitting. The
  IR of the check above had a counter of 64 bits and two floats copied as one `I64`.
- Every call is expanded, those of large functions too. Keeping them as calls was the plan, since Prism measured that
  inlining them costs tens of seconds in the driver, and that copying a function with several returns raises the estimated
  cost of its shaders by 31%. Neither holds for the copies of `swc`: see [the measures](#large-functions).
- It takes over what the optimizer of the GLSL compiler learned on 251 shaders, such as a negation that stays beside
  the branch that uses it.
- A barrier has an effect, which keeps it in place. A derivative or a sample with an implicit level gives the same value
  twice, so two of them can merge. No pass may move one under a condition: this plan has none that moves a computation
  there, and a test looks for it.

### Operations of the GPU

One operation, `Device`, whose `detail` names the function and whose operands are a list, as those of a call. A sample of
a texture gives an `F32x4`. A ray query is a stack slot that only `Gpu` operations use.

Atomics of the GPU are `Device` operations too. Those of the IR order all memory, which a shader must not pay for, and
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

A `Shader.buffer!{T}` is a typed block, `T data[]`, as in GLSL. The operation that gives the address of an element keeps
`T`, and each `Load` and `Store` keeps its type and its constant offset. The backend finds the member of `T` at this
offset and writes the same access chain as a GLSL compiler: one load for a vector, the member of an array by its
index.

Several loads of the same element by the same block become one load of the whole structure, when they use at least a
quarter of its bytes. A driver removes what is not used, and SoftGpu reads an element once: `lights.comp` goes from 43
to 29 ms.

The offsets written in the module are those of Swag, so no `std140`, no `std430` and no padding to add by hand. A
`F32x3` that is not on 16 bytes needs `scalarBlockLayout`, which is optional in Vulkan 1.3. On a device without it,
such a load is split.

An access that does not follow `T`, after a cast to other elements, uses a view of the buffer as words. It works, and
`--shader-stats` counts it, because it is slower on SoftGpu.

An index of a table gets `NonUniform` unless it comes from the push constants or from constants. Today `nonuniformEXT`
marks every access of the prelude. `Shader.uniform(index)` states it where the compiler cannot see it.

### Control flow

SPIR-V wants each loop and each selection to name its merge block. The code of Swag has no `goto`, so its graph is
reducible, and the backend rebuilds the structure from dominance after the optimizer. The passes of the GPU plan keep
the shape of the source: a loop that is not unrolled stays one loop.

An exit that crosses several levels needs a variable that tells where to go. `--shader-stats` counts these variables,
and a shader of Prism has none that its GLSL version does not have. Every module of the tests goes through `spirv-val`
when it is installed.

## Permutations

A generic constant replaces the preprocessor. The code is different for each value: `#static if` chooses the
declarations, and an ordinary condition on the constant is folded.

**The program knows it when it is built.** The pass, the filter of a blur. `Swag.shaderOf(traceProbes!{true})` names a
variant, and only those that the program names are compiled. Their arguments are numbers, booleans and values of an
enumeration.

```swag
#[Swag.Shader.Compute(8, 8)]
func traceProbes!{Hardware: bool}(push: ProbePush) { ... }
```

**The scene decides it.** A material permutation is a `ShaderKey`, 64 bits found when a model is opened. Prism gives
these bits as one argument to the compiler that it contains, and gets a module that has only what this material needs.

```swag
#[Swag.Shader.Fragment]
func shadeMaterial!{Key: u64, Pass: ShadingPass}(input: SurfaceVaryings, push: DrawPush)->F32x4
{
    const Material = keyOf(Key)
    var normal = Swag.vecNormalized(input.normal)
    if Material.hasTexture(.Normal)
    {
        normal = perturbedNormal(input, push, normal)
    }
    ...
}
```

A pass that traces rays is chosen the same way, by the materials of the whole scene (`TraceMaterials`). A scene without glass has
no code for the panes that a ray goes through, and one whose surfaces all stop the rays reads no material to know it. The program
only embeds the widest stage: the text of another one has other arguments on its first line, and is made when its pipeline is. While
that pipeline compiles, a wider one gives the same image, and a narrower one sees new panes as surfaces for some frames.

A stage of Prism holds its first line and refers to its files: `stageOf` of `swagshader.swg` makes one. The same files serve many
stages, and copies of them would take 14 MB in the program instead of 1.3 MB.

Fallback pipelines, pipeline lanes and the native cache of the driver stay as they are: they answer the cost of the
driver, which this design does not change.

`#[Swag.Shader.Specialize]` gives a specialization constant of SPIR-V to a program that ships one module for several variants
and leaves the work to the driver. Prism does not use it: a module made for one variant is smaller, its driver works
less on it, and the compiler is there anyway.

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

### Results of step 1.2

`swc` against the better reference of each value, for the four test shaders. `spirv-val` accepts them, none spills a
register, and all of them pass the rule.

| Shader | GPU | Instructions | Inverse throughput | Latency | Vector registers |
| --- | --- | --- | --- | --- | --- |
| [lights](measures/lights.swg) | `navi31` | 191 against 191 | 531 against 595 | 4467 against 4980 | 48 against 48 |
| | `navi21` | 159 against 163 | 957 against 1083 | 4691 against 5369 | 40 against 48 |
| [cull](measures/cull.swg) | `navi31` | 371 against 371 | 198 against 198 | 1448 against 1448 | 48 against 48 |
| | `navi21` | 320 against 320 | 283 against 283 | 1499 against 1499 | 40 against 40 |
| [taa](measures/taa.swg) | `navi31` | 1899 against 1913 | 439 against 435 | 3951 against 3912 | 84 against 84 |
| | `navi21` | 1715 against 1724 | 682 against 690 | 4092 against 4137 | 80 against 80 |
| [clustercut](measures/clustercut.swg), the cut | `navi31` | 11385 against 11442 | 1975 against 16225 | 11853 against 81124 | 120 against 120 |
| | `navi21` | 9933 against 10249 | 3071 against 20523 | 12286 against 82090 | 128 against 128 |
| clustercut, the occlusion test | `navi31` | 639 against 700 | 341 against 897 | 4088 against 10763 | 60 against 60 |
| | `navi21` | 572 against 628 | 518 against 1359 | 4142 against 10870 | 64 against 64 |
| clustercut, the reset | `navi31` | 49 against 49 | 25 against 25 | 398 against 398 | 12 against 12 |
| | `navi21` | 43 against 43 | 25 against 25 | 399 against 399 | 8 against 8 |

**The latency and the throughput of `clustercut` do not promise a shader seven times as fast.** RADV counts the blocks of a
loop 8 times, and those of a choice for a part. The references and the first version of the cut, which had one of these
loops, have the same cost when each block counts once: 130,000 cycles. The references have more loops, among them those that Mesa makes for the calls that return early.
The number of instructions is the safe comparison, and a GPU gives the real one.

The results were compared too, on SoftGpu:

- `cull` gives the same bytes as its reference, and `lights` the same results.
- `taa` rounds in another order than its reference. In the 31 frames of the test of the temporal accumulation, 1.4% of
  the bytes that it writes differ. Most differ by a few steps of a half float, but some pixels by up to 0.9: the shader
  compares neighbors that are equal but for a rounding, and then takes another one. The two GLSL compilers differ from
  each other in the same way, for 0.7% of the bytes and by up to 0.83.
- `clustercut` gives the same bytes as its reference in the 2,859 dispatches of the seven scenes of
  `cpudevice.meshclusters.swg`. These scenes do not run every step, so the other ones ran on the same memory with other
  push constants: 7,140 dispatches of the cut and 1,560 of the occlusion test, with the same bytes too. Four steps had
  nothing to write there, those that raise the priorities, clear the bits, test a hidden group and queue one again: the
  comparison says nothing about them.

- 5,640 random programs, with loops in choices and functions that return from both, give the same values on SoftGpu as
  the same functions on x64. 2,400 of them use `tls` variables.

No frame ran on a GPU with these shaders yet. The time on the Arc and the RTX is the part of the rule that is left.

SoftGpu takes 14.2 ms for 4,096 blocks of `cull` and 11.8 ms for the reference. It runs `Fma` through the library of
functions and has one instruction for the product of a matrix and a vector. `lights` is faster than its references
there.

### Results of step 1.3

The two stages of a mesh, the grid of Prism and the last pass of its image, against the better reference of each value.
None spills a register.

| Shader | GPU | Instructions | Inverse throughput | Latency | Vector registers |
| --- | --- | --- | --- | --- | --- |
| [forward](measures/forward.swg), the vertex | `navi31` | 270 against 283 | 119 against 121 | 1487 against 1539 | 48 against 48 |
| | `navi21` | 475 against 485 | 292 against 292 | 1813 against 1986 | 48 against 48 |
| [grid](measures/grid.swg), the vertex | `navi31` | 94 against 97 | 46 against 47 | 741 against 753 | 12 against 12 |
| | `navi21` | 262 against 267 | 97 against 105 | 633 against 645 | 24 against 24 |
| grid, the fragment | `navi31` | 232 against 235 | 161 against 199 | 392 against 489 | 48 against 48 |
| | `navi21` | 201 against 201 | 264 against 330 | 472 against 583 | 32 against 32 |
| [tonemap](measures/tonemap.swg), the fragment | `navi31` | 903 against 929 | 282 against 292 | 1244 against 1247 | 36 against 48 |
| | `navi21` | 771 against 802 | 406 against 426 | 1309 against 1321 | 40 against 40 |
| [material](measures/material.swg), a painted metal | `navi31` | 412 against 408 | 281 against 281 | 2355 against 2340 | 48 against 48 |
| | `navi21` | 340 against 339 | 422 against 420 | 2400 against 2392 | 32 against 32 |
| material, a cutout with ten features | `navi31` | 637 against 629 | 414 against 413 | 3232 against 3814 | 48 against 48 |
| | `navi21` | 523 against 523 | 612 against 612 | 3296 against 3880 | 32 against 32 |
| material, a flat color | `navi31` | 227 against 231 | 202 against 202 | 578 against 609 | 36 against 36 |
| | `navi21` | 188 against 188 | 278 against 278 | 643 against 638 | 32 against 32 |
| [textures](measures/textures.swg), the fog of a volume | `navi31` | 150 against 152 | 358 against 380 | 4235 against 4234 | 24 against 24 |
| | `navi21` | 126 against 127 | 550 against 593 | 4256 against 4263 | 24 against 24 |
| textures, the pyramid of depths | `navi31` | 277 against 275 | 435 against 435 | 6956 against 6955 | 24 against 24 |
| | `navi21` | 256 against 255 | 690 against 690 | 11037 against 11036 | 24 against 24 |
| textures, the light of the surroundings | `navi31` | 240 against 243 | 403 against 423 | 2410 against 2585 | 36 against 36 |
| | `navi21` | 198 against 197 | 646 against 677 | 2593 against 2775 | 32 against 32 |
| textures, the samples of a pixel | `navi31` | 74 against 75 | 202 against 203 | 3237 against 3245 | 24 against 24 |
| | `navi21` | 67 against 67 | 392 against 392 | 6275 against 6275 | 16 against 16 |
| textures, a soft shadow | `navi31` | 1246 against 117 | 528 against 384 | 8448 against 6148 | 24 against 36 |
| | `navi21` | 1077 against 95 | 718 against 430 | 8487 against 6182 | 24 against 24 |
| [rays](measures/rays.swg), the nearest hit | `navi31` | 1484 against 1481 | 9082 against 9086 | 72654 against 72686 | 84 against 72 |
| | `navi21` | 1338 against 1334 | 12633 against 12651 | 75798 against 75905 | 80 against 80 |
| rays, the light through the transparent surfaces | `navi31` | 1346 against 1351 | 7887 against 7912 | 63097 against 63298 | 72 against 72 |
| | `navi21` | 1240 against 1237 | 8036 against 8028 | 64285 against 64222 | 64 against 64 |
| [meshlets](measures/meshlets.swg), the task | `navi31` | 1234 against 1184 | 446 against 976 | 3564 against 7806 | 72 against 72 |
| | `navi21` | 1199 against 1207 | 495 against 971 | 3533 against 7766 | 64 against 64 |
| meshlets, the mesh | `navi31` | 398 against 401 | 1367 against 1713 | 10940 against 13700 | 96 against 96 |
| | `navi21` | 374 against 366 | 1390 against 1592 | 8342 against 9554 | 80 against 80 |

`material` is the G-buffer pass of `forward.frag`. **One module serves the three materials.** Its specialization gives
the key of each, while each reference is compiled from the GLSL with the macros of this key, as Prism does today. So a
choice left to the driver costs nothing on the GPU.

**The soft shadow does not pass [the rule](#the-rule) as it is written.** It reads a map in 16 turns. `swc` writes them one
after the other. RADV does the same with the reference of Prism, and keeps the loop of the one of `glslang`, which has the
better values. The two shapes cannot be compared with these numbers:

- RADV does not know the number of turns. The same GLSL loop gets a latency of 6148 on `navi31` with 8 turns and with 16.
  With its 8 turns written out, it gets 4131, so a loop costs more than its copies as soon as the turns are counted right.
- With the same shape, the Swag version is the better one when the turns are written out: 1246 instructions against 1359 and
  a latency of 8448 against 8511 on `navi31`, 1077 against 1158 and 8487 against 8576 on `navi21`. As a loop, it stays
  within 1% on `navi31`, but it takes 97 instructions against 95 and 32 registers against 24 on `navi21`.
- The copies make the code ten times as long, and RADV does not count what it costs to fetch it. Only the time on a GPU
  can tell whether 16 copies of this size are the right choice.

**The nearest hit takes more registers on `navi31`**, 84 against 72, which is above the limit too. Mesa needs 69 of them
before it orders the instructions, against 66, and gives them by groups of 12. Three values that `swc` computes before a
loop make the difference. RADV finds the same throughput for both, since 84 registers still leave room for all the
invocations that `navi31` runs at once. When these three values stay in the loop, the shader takes 72 registers, but the
same choice costs `lights` up to 18% of its throughput.

The second shader of `rays` first took 80 registers on `navi21`, and a third of its throughput. It read a row of a
material whose last lane told which coordinates to use, then kept the other lanes while it read them. `swc` now reads
these lanes again when they serve, as the GLSL version does.

**The task is not twice as fast as these numbers say.** RADV gives a part of its cost to a choice inside another one, and
the Swag version has more of them in one another. When only the loops count, 8 times for each level, it runs 15% fewer
instructions than the better reference. It is also longer, by 4% on `navi31`, since `swc` writes the three turns of the
test of the frustum one after the other. The mesh is longer by 2% on `navi21`. RADV compiles both stages without the
extension, which it only announces for a real card.

One other value is above the limit: the instructions of the cutout on `navi31`, by 1.3%. The two
versions have the same number of computations and of reads there. The eight others are hints of the scheduler of Mesa,
such as `s_delay_alu` and `s_clause`, whose number depends on the order of the instructions. `navi21`, which has fewer
of them, gives the same number for both.

#### Large functions

A function of 40 lines with a loop, a `return` before it, another one in it and `continue`, called 1 and 32 times by a
compute shader. The third line is the same GLSL with its calls kept, which the driver expands by itself.

| Calls | Version | Instructions | Inverse throughput | Latency | Module | Driver |
| --- | --- | --- | --- | --- | --- | --- |
| 1 | `swc` | 157 | 131 | 1836 | 4 KB | 2.1 to 2.7 ms |
| | `glslang` and `spirv-opt -O`, copied | 190 | 159 | 1893 | 4 KB | 2.3 to 3.0 ms |
| | `glslang`, with calls | 168 | 118 | 1849 | 6 KB | 2.3 to 3.6 ms |
| 32 | `swc` | 4659 | 3756 | 46121 | 87 KB | 44 to 57 ms |
| | `glslang` and `spirv-opt -O`, copied | 5929 | 4831 | 48222 | 73 KB | 49 to 55 ms |
| | `glslang`, with calls | 5072 | 3317 | 46419 | 19 KB | 44 to 47 ms |

These are the values for `navi31`, and `navi21` ranks them alike. The version with calls has the better throughput only
because RADV gives a smaller part of its cost to each choice inside another one: a turn of its loop runs 115 instructions,
against 105 for `swc`. The driver takes about the same time for the longer module. It builds `clustercut`, the longest
shader of Prism, in 213 ms against 360 ms for the version of Prism. So a function kept as a call would only make the
modules shorter, for a second way to pass addresses in the backend.

With the order of the sums, `lights` also gains 4% of inverse throughput, and the other shaders of step 1.2 stay within
two instructions of their results.

### The rule

Each shader had two references, compiled from its GLSL version: the compiler of Prism, and `glslang` with `spirv-opt
-O`. The Swag version replaced it when all of this holds against the better of the two:

| What | How | Limit |
| --- | --- | --- |
| Latency and inverse throughput | RADV without a card, for `navi21` and `navi31` | No value more than 1% higher |
| Registers | The same | No spilled register that the reference does not have. The inverse throughput counts the waves that the others leave room for |
| Instructions | The same | Less than 10% more. Their number is a size: a loop that the driver unrolls adds to it and takes less time |
| Time on a GPU | `bench/render-benchmark`, on the Arc and the RTX that Prism already uses | Within the spread of repeated runs of the reference |
| Time to cook a shader | In the program, once warm | None: see [the cost](#the-cost-of-a-cook), which a cook pays once |
| Time of the driver to build the pipeline | With an empty driver cache | Within the same spread |

**The GPU decides.** The time on `Gpu.SoftGpu` is recorded beside these values and rejects nothing: no change that
makes a GPU slower is made for it. SoftGpu runs one instruction after the other, so a module with other instructions can
cost it more, and it is SoftGpu that is then improved.

A shader is not tuned by hand to hide a defect of the compiler. A change of the optimizer is still held to this rule,
against the words that the same shader had before it. The statistics of RADV are not kept in the repository yet, so no
test does this comparison: it is made by hand.

`Gpu.SoftGpu` runs the new modules without a change, and its checks of undefined operations test the backend for
free. Later, `CpuDevice` can run a shader as x64 code, since it is the same source. The lanes of a quad and the
barriers of a workgroup have to advance together, so this is a project of its own.

## Tools

- `swc build` and `swc sema` compile the shaders of a program with it. Errors are those of any Swag source.
- `--shaders-dir DIR`, for `swc sema` and `swc build`, writes one `.spv` for each entry point, for `spirv-val`,
  RenderDoc and the shader statistics of Mesa.
- `--shader NAME`, for `swc sema`, compiles one entry point alone: nothing else of the program is checked, so the
  twenty shaders of an example take a fraction of a second. Its generic arguments follow, as `trace:4,1`. The line
  `[swag.shader]` tells its stage, its workgroup, the sizes of its constants and the structures that the program fills for
  it. `Gui.Canvas` uses it to change the shaders of a script that runs: it follows the file of the script, though not
  the files that it takes with `#load`.
- `--shader-stats` prints, for each entry point, its instructions, the accesses by words, the vectors that
  were taken apart and the variables added for the control flow. A line of the source goes with each, so that the
  cause is found.
- `--debug` writes the names and the lines in the module.
- An unchanged shader is not compiled again: its key is the IR that its entry point reaches.

## The shaders of Prism

### The files

A shader file is compiled twice.

- **As a source of Prism.** Its structures are those that the renderer fills, so a push block is declared once. `swc
  sema` checks its code and compiles its entry points that are not generic, so that a mistake is an error of the build.
- **As a text.** The program embeds it, without its comments, and gives it to the compiler for each variant.

So these files are in the namespace `Shading`, and only use each other and `Swag`.

### One function for both sides

**A formula has one text.** The renderer calls the functions of its shaders in place of copies of them: the shape of the
cluster pages, the exposure, the area lights, the occlusion of the horizon, the lights of a cluster, sRGB, the wind and all
the rules of the probes are written once.
Their constants have one declaration too. A test then checks what the GPU runs, by an ordinary call.

- **What can run on both sides** calls no function of `Swag.Shader` that a processor lacks, and gets its memory by a pointer:
  the shader makes it from a descriptor, and the CPU from its own array.
- **`#static if #arch == .SpirV`** is for the rare line that differs, such as a limit that a device checks by itself.
- **`private`** hides from the renderer what only a shader needs.
- **A table of numbers is `#run` of the function that makes it**, in the text of a shader as in the renderer. The disks of
  the filters are `goldenDisk`, and the 256 values of sRGB that the CPU device reads come from the `decodeSrgb` that a
  shader calls. Nothing has to be computed when the program starts, and no list of digits hides where it comes from.

**A structure has one declaration too, in the shader.** The renderer makes a value of this type and gives its fields by
name, so a field that moves, or that changes its type, moves on both sides or does not compile. An `#assert` of the size,
which compared two declarations before, sees neither.

- The renderer never gives the fields by position, as `{tables, lights, frame}`: numbers convert to each other, so a value in
  another field compiles, and only an image shows it.
- The host has its own matrices and vectors: `columnsOf`, `vectorOf` and `numbersOf` of `swagshader.swg` convert them.
- A record that starts at any word of a buffer has arrays of `f32` in place of vectors, and its words are taken by
  `#offsetof` of the field, never by a number.
- What the renderer computes about such a record is an `impl Shading.X` in its own files, as `MaterialConstants.from`.

**A fact of the device is a constant of the text.** A shader is compiled on the machine where it runs, so what is known
there does not have to be tested for each pixel. `vertexpages.swg` holds one constant, which Prism writes again for a
device whose buffer descriptors are short. The shaders of the others lost a third of their instructions, in the driver of
AMD, when the traced passes stopped testing it at each vertex.

### Resources with a type

**The type of a push constant says what its descriptor is.** `shaders/common.swg` declares one structure of a single number for
each kind, so the block keeps its size and the module its instructions.

| Type | Resource | In the shader |
|---|---|---|
| `Sampled`, `SampledCube`, `SampledVolume` | An image that is read | `push.color.fetch(at)`, `push.color.sample(push.sampler, uv)` |
| `Texels!{.Rgba16F}`, `VolumeTexels!{.Rgba16F}` | An image that is written, with its format | `push.output.image()` |
| `SamplerSlot` | A sampler | Given to `sample` |
| `ConstElements!{T}`, `Elements!{T}` | A buffer of `T`, read or written | `push.cells[index]` |

- The descriptor zero is no resource, which `exists()` tells.
- A sampler given in place of an image, a buffer of another structure or an image of another format is an error of the build.
- A screen pass binds its resources by field, and `ScreenDispatch.bind` checks that the kind of each is the one that the field has.
- A number stays a `u32` where one field serves several kinds, and in the records packed by four numbers. The shader then
  names the kind where it reads: `Sampled{push.pass.z}`.

### Reading memory

An access costs more than a few computations, on every GPU. Where the descriptor differs between the invocations, the
driver of AMD also writes a loop around it.

- Read a structure by rows of four numbers rather than field by field.
- Read at once the words that a packed record can need, then take the fields apart, rather than test which word each field
  is in. A vertex of a cluster page is three groups of words, whatever its layout.

### Cooking

A stage in Swag is one text: a line that names the function and the bits of its generic arguments, then the files. `ShaderCache.find` looks it up in the tiers without ever compiling,
`ShaderCache.cook` compiles what no tier holds, on a pipeline lane, while a frame draws with the fallback.

- **The key** hashes the text, so the arguments too, and `Driver.ShaderVersion`, the version of the code that `swc`
  generates for shaders.
- **`ShaderVersion` is raised by hand** with each change that gives other words to a shader, an optimization too. Every
  shader is then cooked again. The version of `swc` is not in the key, so the rest of the compiler can change without a
  cook. A test compiles two frozen stages of Prism, and fails when their words change and the version does not. It does
  not see a change that leaves those two as they are.
- **A baked set** is made and shipped as now. A program that has one opens its cache with `compile` off.
- **Nothing is read from the disk.** The runtime, with the vectors and `Swag.Shader`, is already inside the compiler.
- **Lanes compile together.** A compilation only reads the sources, makes everything else for itself, and waits for no
  other one. The module has no variable that two compilations share: a syntax that several of them read is never written,
  and what runs at compile time for a device only uses the interpreter, since machine code would need the signals of the
  process. A test compiles different shaders on many threads, from the same sources and from others, and compares every
  word with a compilation alone.
- **It is not a sandbox.** The device program refuses what a shader cannot do, but the shader is one that the program
  chose to load.

### Reload

`VulkanDevice.watchShaders` makes a device draw with the shader files of a folder as soon as they are saved. It is a command of the
view, `prism.view.shaderReload.start`, given while the program runs: no option, no variable and no restart. A stage is already a text cut into named files, compiled on a lane, so a reload only makes this text again
and gives it to a lane.

- **The text finds the file.** The names in a stage are not always those on the disk. The file is the one whose text, once
  embedded, is equal. For a file edited since the build, it is the one with a fitting name and the most lines in
  common. The program embeds nothing for this.
- **The host does not change.** The structures and the constants of a shader file are also compiled into the renderer.
  A lane compares the push constants, the groups and the attributes of the new stage with those of the embedded text, and
  refuses what differs. SPIR-V does not tell which records of a buffer the renderer fills, so a structure that changed is only
  pointed out.
- **No tier gets the result.** The words found in a tier are used, such as when an edit is undone, but those of an edit stay in
  the process.
- **The device always knows its files.** One that has the compiler keeps the texts of the files of its pipelines, each once, so
  that it can follow a folder at any time. One that only reads baked shaders keeps nothing.

### The cost of a cook

Time in one process, once warm, on one thread:

| Shader | `swc` | GLSL compiler of Prism |
| --- | --- | --- |
| `cull` | 2.7 ms | 0.14 to 0.39 ms |
| `taa` | 9.7 ms | 1.1 to 1.7 ms |
| Test material | 5.8 ms | Not the same shader |
| `clustercut`, the longest one | 81 ms | Not measured |

About two thirds of it are the optimizer. A cook is paid once for each variant, on a lane, and never with a baked set:
what it makes longer is the first launch without one. The work of the driver on the module is of the same order.

## Phases

Each phase leaves `master` working.

| Phase | Where | Content | Done when |
| --- | --- | --- | --- |
| 1. Compiler (done, but for the time on a GPU) | `swc`, the runtime, the reference | Swag compiles to SPIR-V, in the three steps below. Prism does not change | Every kind of shader that Prism has compiles from Swag and passes [the rule](#the-rule) on the test shaders |
| 2. Port (done) | Prism | The compiler in Prism, then the shaders in Swag beside the GLSL: compute first, then graphics, then materials with every `ShaderKey` | Every pipeline draws the same picture in both languages, and passes the rule |
| 3. Switch (done, but for the kept statistics) | Prism | Swag becomes the only language. The GLSL, its compiler, its tests and the preludes go | Prism has no other shader language |

Pixel follows with its own plan, [One GPU layer](../gpu/README.md): it leaves OpenGL, and its shaders become Swag
functions. Nothing here depends on it.

A codec that reads the shaders of other languages, as Prism reads images and scenes, was a part of this design. It is
left out: the shaders of Prism are written again by hand, and nothing else needs it now.

### Phase 1: the compiler

| Step | Content | Done when |
| --- | --- | --- |
| 1.1 Vectors (done) | `#simd` with two and three lanes, swizzles, the functions of `Swag` on vectors, for x64 only | The tests of the language and the reference cover them, and programs without vectors compile to the same code in the same time |
| 1.2 Compute (done) | Vectors and typed buffers in the IR, `Swag.Shader`, `shaderOf`, push constants, `groupshared`, atomics, images, GPU plan, SPIR-V backend, `--shaders-dir`, `--shader-stats` | The four test shaders pass the rule |
| 1.3 Other stages (done) | Vertex and fragment, varyings, derivatives, ray queries, task and mesh stages, specialization constants | One test shader of each kind passes the rule |

Phase 1 leaves these points open:

- The time on a real GPU, which decides for the soft shadow and for the values just above the limit in
  [the results](#results-of-step-13).
- The names and the lines that `--debug` writes in a module.

- **It is useful alone.** Step 1.1 gives vectors to every Swag program. After step 1.2, any program that uses Vulkan
  can write its compute shaders in Swag, with or without Prism.
- **The test shaders live with the tests of the compiler.** They are `lights.comp` of the [measures](#measures), and
  the `cull`, `taa` and `clustercut` of Prism, the longest one, written in Swag by hand.
- **Prism is only a tool here.** Its SoftGpu runs the modules to compare results and times, as `spirv-val` and RADV
  check them. The time on a real GPU needs a renderer around the shaders: it is measured from phase 2.

`swc` has no shader, so its base does not need to know them. `runtime/gpu.swg` is the exception: it can only use what
the base reads, or `tools/compiler/swc-base.json` needs a new `step`.

### Phase 2: the port

Each folder was ported as it was, without a change of its optimizations. The scripts and the options that compared both languages went
with the GLSL.

**What the port measured**, on RADV against the better of the two references:

| Shader | Latency, `navi31` | Inverse throughput, `navi31` | Passes |
| --- | --- | --- | --- |
| `cull` | 1448 for 1448 | 198 for 198 | Yes |
| `bloom` | 4141 for 18536 | 890 for 4372 | Yes |
| `exposure.histogram` | 1984 for 2163 | 208 for 264 | Yes |
| `exposure.resolve` | 1520 for 1522 | 95 for 95 | Yes |
| `exposure.local` | 10068 for 11124 | 1646 for 1670 | Yes, with 72 registers for 48: to time on a GPU first |
| `transmissionrefresh` | 634 for 634 | 40 for 40 | Yes |
| `jointpalette` | 5235 for 5716 | 327 for 357 | Yes |
| `streamingdepth` | 6678 for 6692 | 417 for 418 | Yes |
| `downsample` | 2992 for 4772 | 218 for 327 | Yes |
| `opaquecopy` | 615 for 615 | 38 for 38 | Yes |
| `guide` | 895 for 895 | 56 for 56 | Yes |
| `contactshadow` | 2637 for 2689 | 303 for 325 | Yes |
| `cut` | 1499 for 1499 | 123 for 123 | Yes |
| `gtao` | 12300 for 12350 | 2102 for 2118 | Yes |
| `hzb` | 941 for 1279 | 64 for 90 | Yes |
| `hzb`, for the culling | 3771 for 6955 | 236 for 435 | Yes |
| `taa` | 2457 for 3912 | 396 for 435 | Yes |
| `trace`, for reflections | 3698 for 3713 | 508 for 512 | Yes |
| `trace`, for diffuse light | 7437 for 8071 | 1289 for 1299 | Yes |
| `resolve`, for reflections | 5245 for 5281 | 634 for 642 | Yes, with 72 registers for 60 |
| `resolve`, for diffuse light | 5880 for 5762 | 588 for 566 | No, by 2% and 4%: to time on a GPU first |
| `tracedreflections.clear` | 358 for 358 | 1432 for 1432 | Yes |
| `tracedreflections.compose` | 1714 for 1985 | 147 for 147 | Yes |
| `tracedreflections.screen` | 3574 for 4950 | 512 for 632 | Yes |
| `tracedreflections.resolve` | 4448 for 4903 | 606 for 629 | Yes |
| `glassreflections.temporal` | 2435 for 6356 | 152 for 472 | Yes, with loops written out: to time on a GPU first |
| `glassreflections.spatial` | 1478 for 5090 | 134 for 517 | The same |
| `temporal`, for an occlusion | 7874 for 9382 | 1566 for 2318 | Yes |
| `temporal`, for reflections | 11089 for 13107 | 2019 for 2963 | Yes, with 72 registers for 64 on `navi21` |
| `temporal`, for diffuse light | 8338 for 10269 | 1799 for 2656 | Yes |
| `temporal`, for the final gather | 26432 for 28704 | 7029 for 8037 | Yes, with 72 registers for 60: to time on a GPU first |
| `gatherfilter` | 6861 for 7545 | 1056 for 1508 | Yes, with 17% more computations in the loops written out |
| `lightclusters`, count | 6985 for 7093 | 442 for 474 | Yes |
| `lightclusters`, offsets | 6261 for 6261 | 391 for 391 | Yes |
| `lightclusters`, list | 7982 for 8117 | 499 for 507 | Yes |
| `alphaclear` | 378 for 378 | 27 for 27 | Yes |
| `gatherplace` | 15078 for 17123 | 3358 for 3484 | Yes, with 87 reads for 108 |
| `visibilityclassify`, clear | 429 for 429 | 27 for 27 | Yes |
| `visibilityclassify`, pixels | 2608 for 2668 | 163 for 167 | Yes, with 23 reads for 27 |
| `visibilityclassify`, list | 17000 for 17000 | 1062 for 1062 | Yes |
| `tracedocclusion`, software | 199641 for 199044 | 49910 for 49761 | Yes, with 81 reads for 89 |
| `tracedocclusion`, ray queries | 161652 for 160573 | 20206 for 20072 | Yes, with 90 reads for 99 |
| `tracedshadow`, software | 186954 for 266112 | 46739 for 66528 | Yes, with 3919 instructions for 4478 |
| `tracedshadow`, ray queries | 153060 for 151861 | 19132 for 18983 | Yes |
| `tracedreflections.trace`, software | 197122 for 243485 | 49280 for 60871 | Yes, with 585 reads for 634 |
| `tracedreflections.trace`, ray queries | 130968 for 150661 | 21828 for 30132 | Yes, with 612 reads for 662 and 120 registers for 144 |
| `tracedreflections.glass`, software | 177506 for 187220 | 59169 for 62407 | Yes, with 1017 reads for 1080 |
| `tracedreflections.glass`, ray queries | 145756 for 150723 | 48585 for 50241 | Yes, with 1376 reads for 1440 |
| `glassrefraction`, software | 224386 for 285406 | 56097 for 71352 | Yes, with 384 reads for 397 |
| `glassrefraction`, ray queries | 184683 for 225945 | 46171 for 56486 | Yes, with 613 reads for 627 |
| `probetrace`, plain, software | 72039 for 100411 | 16009 for 40165 | Yes, with 165 reads for 311 |
| `probetrace`, plain, ray queries | 42554 for 64384 | 7092 for 12877 | Yes, with 154 reads for 211 |
| `probetrace`, rich, software | 398432 for 502425 | 159373 for 200970 | Yes, with 1083 reads for 2454 |
| `probetrace`, rich, ray queries | 353120 for 336438 | 88280 for 84109 | 5 % over, with 1102 reads for 1216 |
| `probelight`, plain | 40926 for 52966 | 7089 for 8828 | Yes, with 20 reads for 42 |
| `probelight`, rich | 266944 for 258566 | 44491 for 51713 | 3 % over, with 369 reads for 387 |
| `transparentvisibility` | 210512 for 207175 | 35085 for 34529 | 2 % over on this chip and none on `navi21`, with 1040 reads for 1053 |
| `transparentvisibility.filter` | 8643 for 9980 | 1602 for 1599 | Yes |
| `finalgather`, software | 691414 for 1013478 | 460943 for 450435 | Yes, with 934 reads for 3100. Registers take 2 % of the throughput on this chip and none on `navi21` |
| `finalgather`, ray queries | 672952 for 715474 | 224317 for 273340 | Yes, with 950 reads for 985 |
| `finalgather`, refresh, software | 1448721 for 2454795 | 482907 for 1227397 | Yes, with 728 reads for 2112 |
| `finalgather`, refresh, ray queries | 1193101 for 1819109 | 298275 for 454777 | Yes, with 739 reads for 757 |
| `probeverify`, software | 54286 for 56081 | 13571 for 18694 | Yes |
| `probeverify`, ray queries | 51426 for 47586 | 12856 for 15862 | 8 % over in latency, on a diagnostic view, with 191 reads for 198 |
| `restir`, draws, software | 176626 for 192161 | 44157 for 48040 | Yes |
| `restir`, draws, ray queries | 142284 for 147917 | 35571 for 36979 | Yes |
| `restir`, shading, software | 57434 for 80430 | 14358 for 20107 | Yes |
| `restir`, shading, ray queries | 48448 for 60155 | 12112 for 15039 | Yes |
| `restir`, filter | 5580 for 6708 | 786 for 1104 | Yes, with 17 reads for 23. A pipeline of its own takes it from 192 registers to 48, in both languages |
| `upscale`, spatial | 1230 for 1613 | 177 for 177 | Yes |
| `upscale`, temporal | 4993 for 5080 | 999 for 1021 | Throughput yes, 2.5 % over in latency on navi21: 5412 for 5278 |
| `instancecull` | 10654 for 14201 | 666 for 1183 | Yes, with 179 reads for 405: what only reads a buffer says so |
| `clustercut`, the cut | 11657 for 81124 | 1943 for 16225 | Yes, with 7740 instructions for 11442 and 473 reads for 741, but most of the latency is that of its branches |
| `clustercut`, occlusion | 10907 for 10763 | 776 for 897 | Yes, with 393 instructions for 700 |
| `virtualpages`, clear | 359 for 359 | 22 for 22 | Yes |
| `virtualpages`, update | 4003 for 5364 | 250 for 335 | Yes, with 243 instructions for 212 and 18 reads for 21 |
| `virtualpages`, requests | 6384 for 8979 | 566 for 640 | Yes, with 362 instructions for 323: each invocation adds its counts once instead of once a page |
| `virtualpages`, allocation | 178719 for 233219 | 11170 for 14576 | Yes, with 121 reads for 168. It also skips the ages that no page has, each of which cost 17 barriers |
| `virtualpages`, records | 13235 for 15233 | 827 for 952 | Yes |
| `virtualpages`, culling | 58158 for 89904 | 9693 for 14984 | Yes, with 87 reads for 159 |
| `virtualpages`, tables | 1453 for 1877 | 91 for 117 | Yes |
| `visibilityraster`, clear | 4036 for 4031 | 252 for 252 | Yes, with 14 reads and writes for 18 |
| `visibilityraster`, merge | 1913 for 1913 | 120 for 120 | Yes |
| `visibilityraster`, opaque | 16308 for 17164 | 2718 for 2861 | Yes, with 3447 instructions for 3961, 100 reads for 220, and on `navi21` 80 registers for 128 |
| `visibilityraster`, masked | 39207 for 40968 | 13069 for 13656 | Yes, with 133 reads for 273. RADV unrolls the loop of a quad here and not in the reference: this is against the reference with that loop unrolled too. As it is, the reference counts 27351 and 9117 |
| `virtualcopy`, vertex | 458 for 474 | 92 for 102 | Yes |
| `virtualmark` | 46814 for 83292 | 3237 for 5991 | Yes, with 20 reads for 46: the marks copy the record of the light at once |
| `volumetricfog`, depth of the columns | 12825 for 12832 | 802 for 802 | Yes |
| `volumetricfog`, dilation of the columns | 8614 for 8609 | 538 for 538 | Yes |
| `volumetricfog`, cells | 29641 for 39595 | 3172 for 7919 | Yes, with 51 reads for 106 and 72 registers for 144 |
| `volumetricfog`, cells of dilated columns | 25109 for 34449 | 2555 for 6890 | Yes, with 55 reads for 110 and 72 registers for 144. It has 10 % more instructions on `navi21` |
| `volumetricfog`, marks | 11547 for 16985 | 1175 for 1551 | Yes, with 8 reads for 30 |
| `volumetricfog`, marks of dilated columns | 7295 for 12436 | 649 for 871 | Yes, with 8 reads for 30 |
| `volumetricfog`, integration | 11326 for 11283 | 708 for 705 | Yes |
| `volumetricfog`, integration of dilated columns | 4064 for 4234 | 304 for 380 | Yes |
| full screen, vertex | 67 for 67 | 12 for 12 | Yes |
| `copy` | 583 for 583 | 36 for 36 | Yes |
| `sceneresolve` | 3237 for 3245 | 202 for 203 | Yes |
| `sharpen` | 697 for 697 | 96 for 96 | Yes |
| `postsource` | 13060 for 13140 | 1081 for 1150 | Yes |
| `tonemap` | 1415 for 1489 | 353 for 365 | Yes |
| `depthcopy` | 378 for 378 | 24 for 24 | Yes |
| `background` | 626 for 662 | 64 for 66 | Yes |
| alpha layers, resolve | 862 for 1210 | 80 for 201 | Yes |
| view of a target, vertex | 64 for 297 | 11 for 19 | Yes here. On `navi21` the throughput is 68 for 61: the reference reads its corners in the memory |
| lines, points, shapes, rectangles and glyphs | At most 0.9 % over | At most 0.9 % over, but 58 for 57 for a point | Yes |
| `grid`, fragment | 397 for 498 | 168 for 206 | Yes |
| marks, vertex and fragment | 459 for 472, 168 for 187 | 68 for 69, 41 for 49 | Yes |
| probes of the diagnostic view, vertex and fragment | 573 for 721, 567 for 682 | 150 for 170, 139 for 143 | Yes |
| `equirect` | 559 for 559 | 77 for 77 | Yes |
| `specular` and `sheen` | 2567 for 2585, 4692 for 4776 | 403 for 423, 864 for 904 | Yes |
| `irradiance` | 39881 for 60181 | 11707 for 12263 | Yes |
| `irradiance`, from a cube | 9263 for 12520 | 3317 for 3620 | Yes, with 1110 instructions for 605: its loops are written out |
| `brdf` | 4090 for 5273 | 1496 for 1960 | Yes, with 36 registers for 24. It runs once |
| `forward`, vertex | 590 for 591 | 37 for 37 | Yes |
| `forward`, depth of a mask | 638 for 665 | 40 for 42 | Yes |
| `forward`, identity of the draw | 704 for 706 | 44 for 44 | Yes |
| `forward`, picking | 700 for 703 | 44 for 44 | Yes |
| `forward`, G-buffer with three maps | 1887 for 2051 | 250 for 250 | Yes. One rare set of features is 11 % over in latency, 2032 for 1831 |
| `forward`, light through a pane in a shadow map | 2209 for 2474 | 183 for 184 | Yes |
| `forward`, opaque, point lights | 5113 for 5019 | 673 for 760 | Yes on `navi21`, with 48 registers for 40. 1.9 % over in latency on `navi31` |
| `forward`, opaque, lights without a size | 10413 for 12716 | 1260 for 1503 | Yes, with 48 registers for 48 |
| `forward`, opaque, every light, shadow maps | 35766 for 53774 | 8941 for 17925 | Yes, with 192 registers for 252 and 267 reads for 264 |
| `forward`, opaque, a coat | 9187 for 10797 | 1266 for 1456 | Yes, and so do fibers, a sheen and a film |
| `forward`, opaque, a volume that transmits | 13876 for 14763 | 1832 for 1926 | Yes. A dispersion reads the memory 51 times for 41, with a better latency and throughput |
| `forward`, opaque, every layer | 14380 for 15492 | 2499 for 2593 | Yes, with 96 registers for 96 |
| `forward`, blended | 4766 for 6356 | 521 for 778 | With 1845 instructions for 1273: RADV writes a loop of the lights out |
| `forward`, pane | 9682 for 10639 | 1429 for 1515 | With 60 registers for 48: to time on a GPU first |
| `forward`, capture of the alpha layers | 5226 for 10528 | 620 for 1087 | Yes, with 13 reads for 65 |
| `forward`, resolve of the visibility buffer | 15637 for 24711 | 1461 for 2570 | Yes, with 88 reads for 98 |
| `forward`, resolve with three maps | 24905 for 52494 | 2767 for 7499 | With 142 reads for 101: the loop of the three corners is written out |
| tiles of the resolve, vertex | 386 for 395 | 56 for 64 | Yes |
| `visibilitydepth` | 389 for 389 | 24 for 24 | Yes |
| `volumetricfog`, composition | 2655 for 2714 | 248 for 266 | Yes |
| BC7 encoder of Pixel, `textureblocks.gpu.swg` | 9689 for 9681 | 6328 for 6319 | Yes |
| `probecache` | 7666 for 8322 | 737 for 762 | Yes |
| `probeschedule` | 59741 for 89652 | 15533 for 15863 | Yes |
| `proberelocate` | 4856 for 5696 | 607 for 712 | Yes |
| `probeupdate`, for the irradiance | 4120 for 5109 | 1373 for 1703 | Yes, with 72 registers for 60 |
| `probeupdate`, for the distances | 4031 for 4098 | 504 for 512 | Yes |
| `visibilitytail`, vertices | 7099 for 8389 | 469 for 542 | Yes, with 38 reads for 40 |
| `visibilitytail`, vertices of masked materials | 9323 for 11578 | 639 for 750 | Yes, with 44 reads for 49 and 48 registers for 36 |
| `visibilitytail`, fragments of masked materials | 2105 for 2764 | 132 for 173 | Yes, with 10 reads for 12 |
| Vertices of a mesh, opaque pass | 1240 for 1287 | 77 for 80 | Yes |
| Vertices of packed pages, opaque pass | 5422 for 5739 | 339 for 359 | Yes |
| Vertices of packed pages, four sets of coordinates and colors | 11600 for 17694 | 967 for 1769 | Yes, with 67 reads for 88 |
| Deformed vertices, opaque pass | 12996 for 14229 | 812 for 889 | Yes |
| Deformed vertices, G-buffer | 43539 for 46128 | 2721 for 2883 | Yes |
| `forward.task`, opaque pass | 2615 for 7806 | 391 for 976 | Yes. The GLSL reads each level of the pyramid in a branch of its own |
| `forward.task`, depth pass | 2450 for 3104 | 370 for 476 | Yes, with 16 reads for 30 |
| `forward.task`, shadows | 5398 for 5543 | 675 for 693 | Yes, with 22 reads for 32 |
| `forward.mesh`, opaque pass | 9141 for 13700 | 1143 for 1713 | Yes, with 10 reads for 11 |
| `forward.mesh`, visibility pass | 9466 for 13935 | 1183 for 1742 | Yes, with 11 reads for 12 |
| `forward.mesh`, shadows | 7873 for 10646 | 984 for 1331 | Yes, with 2 % less throughput on `navi21` |
| `forward.mesh` of packed pages, opaque pass | 37582 for 41053 | 4698 for 5132 | Yes |
| `forward.mesh` of packed pages, shadows | 18434 for 21223 | 2304 for 2653 | Yes, with 4 % less throughput on `navi21` |

The lit rows compare with the GLSL that has a loop for the directional lights and one for those of the cluster, as the Swag
versions do. With shadow maps, most of the gain comes from the search of a virtual page: only this search is in a loop, and the
filter comes after it, once for neighbors that find their pages on different levels.

These are estimates of the driver, which counts a loop that it keeps for a fixed number of turns, whatever the real one. `bloom` has fewer such loops, so its
real gain is smaller.

The estimate also gives a smaller part of its cost to a choice inside another one, so two shaders only compare well when
their choices are nested alike. `taa`, `temporal`, `downsample` and `hzb` do the same reads and the same computations as their GLSL
versions: **their lower numbers are no proof of a gain**. `resolve` for diffuse light shows the reverse, with as many reads
and computations as its reference and a higher number. What the driver counts without weights is safer, and there the
Swag versions read the memory less often:

| Shader, on `navi31` | Vector reads of the memory | Vector computations |
| --- | --- | --- |
| `tracedreflections.screen` | 17 for 41 | |
| `tracedreflections.resolve` | 9 for 22 | 427 for 428 |
| `trace`, for diffuse light | 15 for 40 | 794 for 794 |
| `proberelocate` | 15 for 23 | 290 for 337 |
| `probeupdate`, for the irradiance | 37 for 63 | 1078 for 1121 |
| `probeschedule` | 37 for 63 | 986 for 1027 |

These reads are places in the code, and an invocation does not always reach each of them.

A plain `probetrace` is that of a scene without glass, sheets nor emitters. The rich one and its light have fewer
instructions, reads and computations than their GLSL versions, under other conditions: only a time on a GPU can tell
whether the higher estimate is real.

**The images of both versions differ by one level at most, except where a ray grazes an edge.** Such a ray hits or misses for
a difference in the last digit of its origin. With `trace` in Swag, 13 and 24 pixels of two images of 96 by 96 change, by
16 levels at most. A change of the last digit of the origin in the GLSL version moves 27 and 28 pixels of the same images.
The accumulation over time has such an edge too: the history of a very bright pixel beside a dark one is kept or limited.
With the G-buffer in Swag, 6 pixels of an image of a mirror that moves change by 28 levels at most, and so do they when the
GLSL version moves its motion vectors by one last digit.

The resolve of the visibility buffer has a second reason: the place of a pixel in a sliver depends on the last bits of the
corners. A few pixels of an image of 96 by 96 change by 8 levels at most, and others do when only the rounding of the GLSL
version changes.

## Risks

| Risk | Answer |
| --- | --- |
| A pass of the optimizer moves a derivative or a barrier, and the picture is wrong only on some drivers | A plan without a pass that moves a computation under a condition, and tests that look for it |
| RADV hides a loss that another driver has | The time on an Arc and an RTX is part of the rule, and the SPIR-V keeps the shape that a GLSL compiler gives |
| A pass takes a vector apart, or an access loses its type | `--shader-stats` counts them, and the kept statistics fail |
| Cooking is too slow for a first launch | The lanes compile together, and a baked set avoids it. The optimizer is the part to make faster |
| A change of the compiler breaks the program that contains it | The tests of Prism compile every shader with the compiler of the same commit |
| The new vectors slow down or grow the compiler for programs without a shader | Its time and its benchmarks are compared before and after step 1.1 |
| A helper of `Core.Math` made for the CPU ends up in a shader | `--shader-stats` shows the instructions, and `Swag.vecLength` and the others are there |
| The compiler inside Prism makes every program larger | A program with a baked set could leave it out: see [the decisions](#decisions-to-take) |

## Decisions to take

1. **`Core.Math.Vector3`.** It stays a structure of its own here, one cast away. Making it another name of `F32x3`
   would leave one vector in Swag, and would change `length()` or every program that relies on its protection.
2. **A program without the compiler.** Prism contains `swc`, so every program that uses it does. One that ships a baked
   set does not need it. It could be left out by a tag of the build.
