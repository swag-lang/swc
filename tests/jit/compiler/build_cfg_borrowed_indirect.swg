#run
{
    let cfg = deref unwrap Swag.compiler().getBuildCfg()
    Swag.assert(cfg.backendKind == .Executable or
                cfg.backendKind == .SharedLibrary or
                cfg.backendKind == .StaticLibrary)
}

#test
{
    Swag.require(true)
}
