// The library is only known by a path computed at run time. It shares the context and the allocator
// of this program, and uses the same Core.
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
