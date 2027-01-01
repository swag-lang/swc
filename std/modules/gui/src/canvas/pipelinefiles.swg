#global internal
#global namespace Canvas

using Core, Gpu

private struct PipelineFiles
{
    directory: String
    previous:  String
}

private func driverCacheName(key: PipelineCacheKey)->String
    => Format.toString("vulkan-%-%-%-%{X016}.cache", key.vendor, key.device, key.driver, key.pipeline)

impl IPipelineStore for PipelineFiles
{
    mtd const impl load(key: PipelineCacheKey)->Array!{u8} fail
    {
        let name = driverCacheName(key)
        var path = Path.combine(.directory, name)
        if not File.exists(path)
        {
            path = Path.combine(.previous, "shaders", name)
            if not File.exists(path)
            {
                return {}
            }
        }

        return try File.readAllBytes(path)
    }

    mtd const impl save(key: PipelineCacheKey, bytes: [..] const u8) fail
    {
        try Directory.create(.directory, recurse: true)
        try File.writeAllBytesAtomic(Path.combine(.directory, driverCacheName(key)), bytes)
    }

    mtd impl release()
    {
        Memory.delete(me)
    }
}

// Stores the Canvas driver's cache in the user's GUI cache directory. It can start with old Canvas data.
func openCanvasPipelineStore()->IPipelineStore
{
    let files = Memory.new!{PipelineFiles}()
    #static if #os == Swag.TargetOs.Windows
    {
        let local = Env.isSandboxed() ? Env.getSpecialDirectory(.UserAppData) : Env.variable("LOCALAPPDATA")
        if Path.isRooted(local)
        {
            files.directory = Path.combine(local, "Swag", "Gui")
            files.previous  = Path.combine(local, "Swag", "Prism")
            return files
        }
    }

    let temp = Env.getSpecialDirectory(.Temp)
    files.directory = Path.combine(temp, "swag-gui")
    files.previous  = Path.combine(temp, "swag-prism")
    return files
}
