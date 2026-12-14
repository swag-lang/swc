#run
{
    let itf = Swag.compiler()
    let cfg = unwrap itf.getBuildCfg()
    cfg.backendKind = .Executable

    cfg.genDoc.kind         = .Pages
    cfg.genDoc.banner       = "Work in progress: Swag is pre-1.0. Syntax, libraries and these pages change often, and some claims are still being measured."
    cfg.genDoc.titleContent = "Swag"
    cfg.genDoc.css          = "css/style.css"
    cfg.genDoc.theme        = .Dark
}
