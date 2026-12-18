# Compile and cache shaders

`Vulkan.Shader` compiles GLSL to SPIR-V for Vulkan 1.3, caches each stage, and reflects
its resource layout for pipeline creation.

- [[Vulkan.Shader.Compiler]] loads shaderc at run time (`libshaderc.so.1` on Linux, `shaderc_shared.dll`
  from the Vulkan SDK on Windows) and compiles GLSL to SPIR-V 1.6 for Vulkan 1.3.
- [[Vulkan.Shader.Source]] carries [[Vulkan.Shader.CompileOptions]]: shaderc optimization level,
  debug information, automatic resource bindings and automatic stage locations. The cache key
  includes every option. The `Implicit` dialect keeps names and automatic assignments enabled so
  [[Vulkan.Shader.Remap]] continues to match stages by name while performance optimization runs.
- [[Vulkan.Shader.Cache]] treats a compiled shader as a cooked asset: it finds the SPIR-V of a source by
  its content, its included files, its definitions, its target and its compiler in any tier, a
  local one, a baked set shipped read-only with a program, or a shared one, and compiles it only
  when no tier holds it. A program without shaderc finds what its build cooked.
- [[Vulkan.Shader.Reflection.parse]] reads the SPIR-V words of one stage, and [[Vulkan.Shader.Layout.merge]]
  combines the stages of a pipeline into its descriptor sets and push-constant range.

```swag
const ComputeText = """
                    #version 450
                    layout(local_size_x = TILE) in;
                    void main() {}
                    """

let tiers: [2] Assets.Cook.Tier = [{path: "cache/shaders"}, {path: "shaders", access: .Read}]
var cache: Vulkan.Shader.Cache
cache.open({cook: {tiers: tiers}})
let source = Vulkan.Shader.Source{text: ComputeText, stage: .Compute, defines: [{"TILE", "16"}], compileOptions: {optimization: .Performance}}
let words  = try cache.load(source)
let stage  = try Vulkan.Shader.Reflection.parse(words.toSlice())
let layout = try Vulkan.Shader.Layout.merge([stage])
```

Compilation and parsing report malformed input and missing libraries through `fail`. A
[[Vulkan.Shader.Compiler]] is used from one thread at a time. A [[Vulkan.Shader.Cache]] can be shared.
