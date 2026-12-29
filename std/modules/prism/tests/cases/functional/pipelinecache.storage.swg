#global private

using Core

// Vulkan's legacy cache is read until a complete replacement is published in the shader tier.
#test
{
    let directory = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("prism-pipeline-store-%{X016}", Guid64.random().value))
    expect Directory.create(directory, true)
    defer catch Directory.delete(directory, true)
    let store = openPipelineStore(directory)
    defer store.release()
    let key                      = Gpu.PipelineCacheKey{vendor: 4098, device: 29772, driver: 10}
    let name                     = "vulkan-4098-29772-10.cache"
    let legacyPath               = Path.combine(directory, name)
    let published                = Path.combine(directory, "shaders", name)
    let initial:   [..] const u8 = "initial blob"
    let next:      [..] const u8 = "next"
    let following: [..] const u8 = "later"

    discard expect File.writeAllBytes(legacyPath, initial)
    scope
    {
        let readback = expect store.load(key)
        Swag.require(readback.bytes.toSlice() == initial)
    }

    expect store.save(key, next.count + 8, func|next|(into: [..] u8)->u64 fail
    {
        Memory.copy(into.buffer, next.buffer, next.count)
        return next.count
    })

    Swag.require(not File.exists(legacyPath))
    Swag.require((expect File.readAllBytes(published)).toSlice() == next)
    discard expect File.writeAllBytes(legacyPath, following)

    let readback = expect store.load(key)
    Swag.require(readback.bytes.toSlice() == next)
}

// A program that names itself neither reads nor replaces the cache that the others share.
#test
{
    let directory = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("prism-pipeline-owner-%{X016}", Guid64.random().value))
    expect Directory.create(directory, true)
    defer catch Directory.delete(directory, true)
    let shared = openPipelineStore(directory)
    defer shared.release()
    let owned = openPipelineStore(directory, owner: "sample")
    defer owned.release()
    let key = Gpu.PipelineCacheKey{vendor: 4098, device: 29772, driver: 10}
    let common: [..] const u8 = "shared pipelines"
    let own:    [..] const u8 = "own"

    let fillWith = func(store: Gpu.IPipelineStore, key: Gpu.PipelineCacheKey, bytes: [..] const u8)
    {
        expect store.save(key, bytes.count, func|bytes|(into: [..] u8)->u64 fail
        {
            Memory.copy(into.buffer, bytes.buffer, bytes.count)
            return bytes.count
        })
    }

    fillWith(shared, key, common)
    let missing = catch owned.load(key) orelse Gpu.PipelineCacheData{}
    Swag.require(missing.bytes.isEmpty())
    fillWith(owned, key, own)
    Swag.require((expect owned.load(key)).bytes.toSlice() == own)
    Swag.require((expect shared.load(key)).bytes.toSlice() == common)
    Swag.require(File.exists(Path.combine(directory, "shaders", "vulkan-sample-4098-29772-10.cache")))
}
