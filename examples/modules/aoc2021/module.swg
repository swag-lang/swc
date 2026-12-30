#global #[Swag.StrictSafety]

#import("core", location: "swag@std")

#run
{
    let itf = Swag.compiler()
    let cfg = unwrap itf.getBuildCfg()
    cfg.moduleVersion     = 0
    cfg.moduleRevision    = 0
    cfg.moduleBuildNum    = 0
    cfg.embeddedImports   = true
    cfg.safetyGuards      |= .Assert
    cfg.backendKind       = .Executable
    cfg.ignoreInWorkspace = false
    cfg.backendSubKind    = .Default
}
