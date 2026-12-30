#global #[Swag.StrictSafety]

#run
{
    let itf = Swag.compiler()
    let cfg = unwrap itf.getBuildCfg()
    cfg.moduleVersion  = 1
    cfg.moduleRevision = 0
    cfg.moduleBuildNum = 0
    cfg.backendKind    = .Executable

    cfg.genDoc.kind              = .Examples
    cfg.genDoc.banner            = "Work in progress: Swag is pre-1.0. Syntax, libraries and these pages change often, and some claims are still being measured."
    cfg.genDoc.titleContent      = "Swag Language Reference"
    cfg.genDoc.css               = "css/style.css"
    cfg.genDoc.icon              = "favicon.svg"
    cfg.genDoc.outputName        = "language"
    cfg.genDoc.quoteTitleExample = "Result"
}
