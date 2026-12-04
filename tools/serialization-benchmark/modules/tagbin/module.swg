#import("core", location: "swag@std")

#run
{
    let compiler = Swag.compiler()
    let config   = unwrap compiler.getBuildCfg()

    config.moduleVersion     = 0
    config.moduleRevision    = 0
    config.moduleBuildNum    = 0
    config.embeddedImports   = true
    config.safetyGuards      |= .Assert
    config.backendKind       = .Executable
    config.backendSubKind    = .Console
    config.ignoreInWorkspace = false
}
