# Cook shaders

[[Prism.ShaderCache]] treats a compiled shader as a cooked asset of [[Prism.Cook]]: it finds the
SPIR-V of a [[Prism.Vulkan.Shader.Source]] in any tier, a local one, a baked set shipped read-only with a program, or
a shared one, and compiles it only when no tier holds it. The key is the text of the stage and the version of the code
that `swc` generates for shaders. A cache opened with `compile` off finds what a build cooked and compiles nothing.

```swag
const ComputeText = """
    //@swag nothing
    //@file nothing.swg
    #[Swag.Shader(.Compute), Swag.Workgroup(16)]
    func nothing() {}
    """

let tiers: [2] Prism.Cook.Tier = [{path: "cache/shaders"}, {path: "shaders", access: .Read}]
var cache: Prism.ShaderCache
cache.open({cook: {tiers: tiers}})
let words = try cache.load(Vulkan.Shader.Source{text: ComputeText, stage: .Compute})
```

Compilation reports malformed input through `fail`. A
[[Prism.ShaderCache]] can be shared between threads.
