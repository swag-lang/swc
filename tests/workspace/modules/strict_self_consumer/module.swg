#import("strict_self_provider", link: "shared-library")
#import("core", location: "swag@std")

#run
{
    let cfg = unwrap Swag.compiler().getBuildCfg()
    cfg.moduleNamespace = "StrictSelfConsumer"
    cfg.backendKind     = .Executable
}
