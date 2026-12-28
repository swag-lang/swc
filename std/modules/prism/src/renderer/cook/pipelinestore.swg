#global internal

using Core

private struct PipelineFiles
{
    directory:       String
    shaderDirectory: String
    owner:           String     // Program that owns the file, or empty for the shared one.
    cache:           maybe *Cook.Cache
    ownsCache:       bool
}

private struct PipelineReadCharge
{
    memory: Shared!{Cook.MemoryCharge}
}

impl Gpu.IPipelineCacheLease for PipelineReadCharge
{
    mtd impl release()
    {
        Memory.delete(me)
    }
}

// The `vulkan-` prefix makes the cook cache recognize the file as one of its own.
private func pipelineCacheName(owner: string, key: Gpu.PipelineCacheKey)->String
{
    let adapter = Format.toString("%-%-%", key.vendor, key.device, key.driver)
    return owner.count ? Format.toString("vulkan-%-%.cache", owner, adapter) : Format.toString("vulkan-%.cache", adapter)
}

impl Gpu.IPipelineStore for PipelineFiles
{
    mtd const impl load(key: Gpu.PipelineCacheKey)->Gpu.PipelineCacheData fail
    {
        let name = pipelineCacheName(.owner, key)
        var path = Path.combine(.shaderDirectory, name)
        if not File.exists(path)
        {
            path = Path.combine(.directory, name)
        }

        var file   = try File.open(path, .Open, .Read, .Read | .Delete)
        let size   = try file.size()
        var charge = Cook.reserveProcessCookMemory(size, Cook.DefaultMemoryBudget)
        if not charge.hasValue()
        {
            return {}
        }

        var result: #returntype
        result.bytes.resizeUninitialized(size)
        if not try file.readExact(result.bytes.toSlice())
        {
            return {}
        }

        let lease = Memory.new!{PipelineReadCharge}()
        lease.memory = #move charge
        result.lease = lease
        return result
    }

    mtd const impl save(key: Gpu.PipelineCacheKey, capacity: u64, fill: func||([..] u8)->u64 fail) fail
    {
        let cache  = unwrap .cache
        let charge = Cook.reserveProcessCookMemory(capacity, cache.cookMemoryLimit())
        if not charge.hasValue()
        {
            return
        }

        var bytes: Array!{u8}
        bytes.resize(capacity)
        let written = try fill(bytes.toSlice())
        let name    = pipelineCacheName(.owner, key)
        if cache.putLocal(name, bytes.toSlice()[until written]) == .Committed
        {
            catch File.delete(Path.combine(.directory, name))
        }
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

// Supplies the driver's cache in the local shader tier. A Canvas without a runtime shader store
// owns a local cook cache of its own. `owner` names a program that keeps its pipelines in a file of
// its own, in place of the one that all the others share and that holds what each of them built.
func openPipelineStore(directory: string, cache: maybe *Cook.Cache = null, owner: string = "")->Gpu.IPipelineStore
    where result keeps cache
{
    let result = Memory.new!{PipelineFiles}()
    result.directory       = directory
    result.owner           = owner
    result.shaderDirectory = Path.combine(directory, "shaders")
    if let borrowed = cache
    {
        result.cache = borrowed
    }
    else
    {
        let owned = Memory.new!{Cook.Cache}()
        let tiers: [1] Cook.Tier = [{path: result.shaderDirectory}]
        owned.open({tiers: tiers, devicePrerequisite: true})
        result.cache     = owned
        result.ownsCache = true
    }

    return result
}
