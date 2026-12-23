# The GLSL compiler of Prism

`Vulkan.Shader.Glsl` compiles GLSL for Vulkan (`#version 450` and `460`) to SPIR-V 1.6. It has no
dependency but `core`. `Vulkan.Shader.Compiler` is its public face.

## Pipeline

1. **Preprocess** (`scan`, `lexer`, `preprocessor`). One pass over the text with 16- and 32-byte vector
   scans expands the macros, decodes the literals and fills a flat array of 12-byte tokens. Names
   are interned: a name is a `NameId`, and the words of the language have fixed ids (`Word`). A left
   brace knows its right brace.
2. **Declare** (`typeparser`, `declarations`). One thread reads the global declarations in order and
   skips function bodies by their braces. It fills the type table, the constant table, the globals
   and the `Scope`, which are then frozen.
3. **Compile bodies** (`body`, `expressions`, `statements`, `builtins`). Each body is parsed, checked and
   turned into instructions in a single pass, without a syntax tree. Bodies are independent, so a
   large shader compiles them on several threads. A body sees only what the tables hold and the
   declarations that precede it; types and constants it adds go to an overlay table.
4. **Merge** renames what the overlays hold into the module tables, in the order of the functions, so the
   output does not depend on the number of threads.
5. **Optimize** (`optimizer`), when the source asks for it, function by function.
6. **Write** (`writer`) numbers what the entry point reaches and writes the SPIR-V words.

## Rules

- Instructions are SPIR-V words from the start (`WordBuffer`). Only ids differ until the writer:
  a `Ref` says whether it names a local value, a type, a constant or a global.
- Tables are flat arrays indexed by id. There is one hash lookup per distinct spelling, type or
  constant, and none per use.
- Storage belongs to a pooled context and is reused, so a warm compilation allocates almost nothing.
- The order and the choice of floating-point operations follow glslang: a shader computes the same
  bits as before.
- Same input, same words, whatever the thread count.

## Optimization

The driver runs its own optimizer on what it gets, so ours serves two ends: less for the driver to
read, and faster code on the software GPU, which runs the words as they are.

Measured on 251 shaders of Prism with the AMD driver of Mesa 25.2 (RADV, `navi31`), which reports the
instructions, the registers and an estimated cost without the card:

- Copying a function with several returns to its callers needs a loop or a switch to leave the copy. The
  estimated cost of the shaders grew by 31 %, and up to six times for one of them. Such a function stays a call.
- Calls to the large functions stay, since copying them all makes the driver slower for the same code.
- Replacing `!(a < b)` by `a >= b` often keeps both comparisons. A negation is taken by the branch or
  the selection that uses it instead.
- Folding, value numbering and redundant loads give the code that the driver finds by itself.

Against no optimization, the estimated cost of all of them is 6 % lower, that of the median shader is
unchanged, the driver takes about 13 % less time and the SPIR-V is 28 % smaller.

## Not supported

A shader that uses one of these gets an error that names the feature or its extension
(`unsupported`). The compiler never writes a module that leaves one out.

- Stages of ray tracing, their variables and functions, `gl_ScopeShaderCallEXT`, and the ray flags of
  `GL_EXT_ray_flags_primitive_culling`. Ray queries are supported.
- Sparse textures and `textureClampARB`, half-float coordinates and samplers
  (`GL_AMD_gpu_shader_half_float_fetch`), `GL_QCOM_image_processing`.
- `gl_BaryCoordEXT`, `gl_PrimitiveShadingRateEXT`, `gl_FragStencilRefARB`, `gl_DeviceIndex`, fragment
  density, tile images and fragment interlock.
  A block `gl_MeshPerPrimitiveEXT` declared again can still list `gl_PrimitiveShadingRateEXT`: the member is
  left out, and any use of it is an error.
- Atomic operations on floats (`GL_EXT_shader_atomic_float`).
- `#pragma use_vulkan_memory_model`, and `coherent` or `volatile` variables in a shader that needs that
  model, as `gl_ScopeQueueFamily` does.
- Derivatives in compute, task and mesh shaders, and there `texture` with a bias and
  `textureQueryLod`, for which glslang writes an invalid module.
- Transform feedback and the layout `stream`. The stream of `EmitStreamVertex` must be a constant.
- Buffer references, cooperative matrices and vectors, subgroup rotation and partitions, shader
  clocks, `debugPrintfEXT`, and the vendor mesh shaders.

`.length()` of a built-in mesh array, such as `gl_MeshVerticesEXT`, gives the size the layout
declares; glslang wants the array indexed or declared again first.
