#global private

func semaTest001()
{
    let c   = Swag.compiler()
    let msg = c.getMessage()
    let cfg = c.getBuildCfg()
    c.compileString("")
    #assert(#typeof(msg) == maybe *const Swag.CompilerMessage)
    #assert(#typeof(cfg) == maybe *Swag.Build.Config)
}
