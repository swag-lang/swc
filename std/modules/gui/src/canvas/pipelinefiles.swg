#global internal
#global namespace Canvas

using Core, Gpu

private struct PipelineFiles
{
    directory: String
    previous:  String
}

private func driverCacheName(key: PipelineCacheKey)->String
    => Format.toString("vulkan-%-%-%.cache", key.vendor, key.device, key.driver)

impl IPipelineStore for PipelineFiles
{
    mtd const impl load(key: PipelineCacheKey)->PipelineCacheData fail
    {
        let name = driverCacheName(key)
        var path = Path.combine(.directory, name)
        if not File.exists(path)
        {
            path = Path.combine(.previous, "shaders", name)
            if not File.exists(path)
            {
                path = Path.combine(.previous, name)
            }
        }

        var file = try File.open(path, .Open, .Read, .Read | .Delete)
        let size = try file.size()
        if size > 4 * 1024 * 1024 * 1024_u64
        {
            return {}
        }

        var result: PipelineCacheData
        result.bytes.resizeUninitialized(size)
        if not try file.readExact(result.bytes.toSlice())
        {
            return {}
        }

        return result
    }

    mtd const impl save(key: PipelineCacheKey, capacity: u64, fill: func||([..] u8)->u64 fail) fail
    {
        var bytes: Array!{u8}
        bytes.resizeUninitialized(capacity)
        let written = try fill(bytes.toSlice())
        try Directory.create(.directory, recurse: true)
        try File.writeAllBytesAtomic(Path.combine(.directory, driverCacheName(key)), bytes.toSlice()[until written])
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
