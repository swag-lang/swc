#global internal

using Core

private struct PipelineFiles
{
    directory: String           // The local shader tier.
    cache:     maybe *Cook.Cache
    ownsCache: bool
}

// The `vulkan-` prefix makes the cook cache recognize the file as one of its own.
private func pipelineCacheName(key: Gpu.PipelineCacheKey)->String
    => Format.toString("vulkan-%-%-%-%{X016}.cache", key.vendor, key.device, key.driver, key.pipeline)

impl Gpu.IPipelineStore for PipelineFiles
{
    mtd const impl load(key: Gpu.PipelineCacheKey)->Array!{u8} fail
    {
        let path = Path.combine(.directory, pipelineCacheName(key))
        if not File.exists(path)
        {
            return {}
        }

        return try File.readAllBytes(path)
    }

    mtd const impl save(key: Gpu.PipelineCacheKey, bytes: [..] const u8) fail
    {
        discard (unwrap .cache).putLocal(pipelineCacheName(key), bytes)
    }

    mtd impl release()
    {
        if .ownsCache
        {
            Memory.delete(unwrap .cache)
        }

        Memory.delete(me)
    }
}

// Keeps what the driver builds for each pipeline in the local shader tier. A Canvas without a runtime
// shader store owns a local cook cache of its own.
func openPipelineStore(directory: string, cache: maybe *Cook.Cache = null)->Gpu.IPipelineStore
    where result keeps cache
{
    let result = Memory.new!{PipelineFiles}()
    result.directory = Path.combine(directory, "shaders")
    if let borrowed = cache
    {
        result.cache = borrowed
    }
    else
    {
        let owned = Memory.new!{Cook.Cache}()
        let tiers: [1] Cook.Tier = [{path: result.directory}]
        owned.open({tiers: tiers, devicePrerequisite: true})
        result.cache     = owned
        result.ownsCache = true
    }

    return result
}
