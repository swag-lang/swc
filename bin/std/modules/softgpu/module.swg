/*
SoftGpu is a software GPU: a SPIR-V interpreter, a sampler, a rasterizer and an output merger
written in Swag.

It runs shaders without a graphics driver. A caller compiles GLSL to SPIR-V,
binds buffers, textures and samplers through [[SoftGpu.IBindings]], then executes compute
dispatches and draws. It uses [[Core.Math]] for floating-point operations and runs entirely on the
CPU.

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
