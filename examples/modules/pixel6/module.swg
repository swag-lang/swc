#global #[Swag.StrictSafety]

#import("pixelcommon")
#import("pixel", location: "swag@std")
#static if #os == Swag.TargetOs.Windows
{
    #import("win32", location: "swag@std")
}

#run
{
    let itf = Swag.compiler()
    let cfg = unwrap itf.getBuildCfg()
    cfg.moduleVersion     = 0
    cfg.moduleRevision    = 0
    cfg.moduleBuildNum    = 0
    cfg.backendKind       = .Executable
    cfg.ignoreInWorkspace = false
}
