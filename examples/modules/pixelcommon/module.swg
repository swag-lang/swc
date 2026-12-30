#global #[Swag.StrictSafety]

#import("core", location: "swag@std")
#import("gpu", location: "swag@std")
#import("pixel", location: "swag@std")

#static if #os == Swag.TargetOs.Windows
{
    #import("win32", location: "swag@std")
}

#run
{
    let cfg = unwrap Swag.compiler().getBuildCfg()
    cfg.moduleNamespace = "PixelExample"
    cfg.backendKind     = .SharedLibrary
}
