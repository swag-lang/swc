#global #[Swag.StrictSafety]
#import("core", location: "swag@std")
#import("compiler", location: "swag@std")

#run
{
    let cfg = unwrap Swag.compiler().getBuildCfg()
    cfg.backendKind = .Executable
    cfg.name        = "swc"
}
