# Cook shaders

[[Prism.ShaderCache]] treats a compiled shader as a cooked asset of [[Prism.Cook]]: it finds the
SPIR-V of a [[Prism.Vulkan.Shader.Source]] by its content, its included files, its definitions, its
target and its compiler in any tier, a local one, a baked set shipped read-only with a program, or
a shared one, and compiles it with a [[Prism.Vulkan.Shader.Compiler]] only when no tier holds it. A
cache opened with `compile` off finds what a build cooked and compiles nothing.

```swag
const ComputeText = """
                    #version 450
                    layout(local_size_x = TILE) in;
                    void main() {}
                    """

let tiers: [2] Prism.Cook.Tier = [{path: "cache/shaders"}, {path: "shaders", access: .Read}]
var cache: Prism.ShaderCache
cache.open({cook: {tiers: tiers}})
let source = Vulkan.Shader.Source{text: ComputeText, stage: .Compute, defines: [{"TILE", "16"}], compileOptions: {optimization: .Performance}}
let words  = try cache.load(source)
```

Compilation reports malformed input through `fail`. A
[[Prism.ShaderCache]] can be shared between threads.
