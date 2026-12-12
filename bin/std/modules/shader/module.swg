/*
Shader is the shader toolchain of the Swag renderers: it turns GLSL into SPIR-V, cooks the result
into the tiers of a [[Assets.Cook.Cache]], and reflects the descriptor bindings and push constants a
SPIR-V module declares, so that a backend builds pipeline layouts without hand-written tables.

The module talks to no graphics API. A Vulkan backend consumes its SPIR-V directly; an OpenGL
4.6 backend could load the same code through `GL_ARB_gl_spirv`; a Direct3D 12 backend will add a
DXIL target behind the same [[Shader.Source]] and [[Shader.Cache]].

- [[Shader.Compiler]] loads shaderc at run time (`libshaderc.so.1` on Linux, `shaderc_shared.dll`
  from the Vulkan SDK on Windows) and compiles GLSL to SPIR-V 1.6 for Vulkan 1.3.
- [[Shader.Cache]] treats a compiled shader as a cooked asset: it finds the SPIR-V of a source by
  its content, its included files, its definitions, its target and its compiler in any tier, a
  local one, a baked set shipped read-only with a program, or a shared one, and compiles it only
  when no tier holds it. A program without shaderc finds what its build cooked.
- [[Shader.Reflection.parse]] reads the SPIR-V words of one stage, and [[Shader.Layout.merge]]
  combines the stages of a pipeline into its descriptor sets and push-constant range.

```swag
let tiers: [2] Cook.Tier = [{path: "cache/shaders"}, {path: "shaders", access: .Read}]
var cache: Shader.Cache
cache.open({cook: {tiers: tiers}})
let source = Shader.Source{text: computeText, stage: .Compute, defines: [{"TILE", "16"}]}
let words  = try cache.load(source)
let stage  = try Shader.Reflection.parse(words.toSlice())
let layout = try Shader.Layout.merge([stage])
```

Compilation and parsing report malformed input and missing libraries through `fail`. A
[[Shader.Compiler]] is used from one thread at a time; a [[Shader.Cache]] can be shared.
*/

#import("assets")
#import("core")

#run
{
    let cfg = unwrap Swag.compiler().getBuildCfg()
    cfg.moduleVersion   = #swcversion
    cfg.moduleRevision  = #swcrevision
    cfg.moduleBuildNum  = #swcbuildnum
    cfg.moduleNamespace = "Shader"
    cfg.backendKind     = .SharedLibrary
    cfg.repoPath        = "https://github.com/swag-lang/swc/blob/master/bin/std/modules/shader"

    cfg.genDoc.kind         = .Api
    cfg.genDoc.banner       = "Work in progress: Swag is pre-1.0. Syntax, libraries and these pages change often, and some claims are still being measured."
    cfg.genDoc.outputName   = "std.shader"
    cfg.genDoc.titleContent = "Shader"
    cfg.genDoc.icon         = "favicon.svg"
    cfg.genDoc.css          = "css/style.css"
}
