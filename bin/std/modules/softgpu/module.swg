/*
SoftGpu is a deterministic software GPU: a SPIR-V interpreter, a sampler, a rasterizer and an
output merger written in Swag, whose results are bit-identical on every host.

It runs the shaders of a real graphics driver without one. A caller compiles GLSL to SPIR-V,
binds buffers, textures and samplers through [[SoftGpu.IBindings]], then executes compute
dispatches and draws. Every operation is defined on the CPU, in a fixed order, with
reproducible floating-point math, so a rendered image is a valid golden on Windows and Linux.

Prism uses it as the device behind its CPU renderer, which backs the deterministic
rendering goldens of the repository.
*/

#import("core")

#run
{
    let itf = Swag.compiler()
    let cfg = unwrap itf.getBuildCfg()
    cfg.moduleVersion   = #swcversion
    cfg.moduleRevision  = #swcrevision
    cfg.moduleBuildNum  = #swcbuildnum
    cfg.moduleNamespace = "SoftGpu"
    cfg.backendKind     = .SharedLibrary
    cfg.repoPath        = "https://github.com/swag-lang/swc/blob/master/bin/std/modules/softgpu"

    cfg.genDoc.kind       = .Api
    cfg.genDoc.banner     = "Work in progress: Swag is pre-1.0. Syntax, libraries and these pages change often, and some claims are still being measured."
    cfg.genDoc.outputName = "std.softgpu"
    cfg.genDoc.icon       = "favicon.svg"
    cfg.genDoc.css        = "css/style.css"
}
