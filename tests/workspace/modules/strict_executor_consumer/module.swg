#import("strict_executor_provider", link: "shared-library")
#import("core", location: "swag@std")

#run
{
    let cfg = unwrap Swag.compiler().getBuildCfg()
    cfg.moduleNamespace = "StrictExecutorConsumer"
    cfg.backendKind     = .Executable
}
