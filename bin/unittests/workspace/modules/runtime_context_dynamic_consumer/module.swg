// The library is only known by a path computed at run time: it has a runtime, a context and an
// allocator of its own.
#import("core", location: "swag@std", link: "shared-library")
#static if #os == Swag.TargetOs.Windows
{
    #import("win32", location: "swag@std")
}

#run
{
    let cfg = unwrap Swag.compiler().getBuildCfg()
    cfg.moduleNamespace = "RuntimeCtxDynamicConsumer"
    cfg.backendKind     = .Executable
}
