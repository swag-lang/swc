#global #[Swag.StrictSafety]
#global internal

using Core

// Resolves the local root shared by cooked assets, shaders and device pipeline caches.
func defaultCacheDirectory()->String
{
    #static if #os == Swag.TargetOs.Windows
    {
        // Use the sandbox's application-data directory when filesystem writes are isolated.
        let local = Env.isSandboxed() ? Env.getSpecialDirectory(.UserAppData) : Env.variable("LOCALAPPDATA")
        if Path.isRooted(local)
        {
            return Path.combine(local, "Swag", "Prism")
        }
    }

    return Path.combine(Env.getSpecialDirectory(.Temp), "swag-prism")
}
