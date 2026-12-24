#global private

func semaTest001()
{
    let c   = Swag.compiler()
    let cfg = c.getBuildCfg()
    #assert(#typeof(cfg) == maybe *Swag.Build.Config)
}
