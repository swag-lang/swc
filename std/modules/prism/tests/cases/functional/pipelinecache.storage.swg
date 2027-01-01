#global private

using Core

// Each pipeline keeps its own blob in the shader tier: a save replaces that one alone.
#test
{
    let directory = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("prism-pipeline-store-%{X016}", Guid64.random().value))
    expect Directory.create(directory, true)
    defer catch Directory.delete(directory, true)
    let store = openPipelineStore(directory)
    defer store.release()
    let first                = Gpu.PipelineCacheKey{vendor: 4098, device: 29772, driver: 10, pipeline: 1}
    let second               = Gpu.PipelineCacheKey{vendor: 4098, device: 29772, driver: 10, pipeline: 2}
    let initial: [..] const u8 = "initial blob"
    let other:   [..] const u8 = "other"
    let next:    [..] const u8 = "next"

    Swag.require((expect store.load(first)).isEmpty())
    expect store.save(first, initial)
    expect store.save(second, other)
    Swag.require((expect store.load(first)).toSlice() == initial)
    expect store.save(first, next)
    Swag.require((expect store.load(first)).toSlice() == next)
    Swag.require((expect store.load(second)).toSlice() == other)
    Swag.require(File.exists(Path.combine(directory, "shaders", "vulkan-4098-29772-10-0000000000000001.cache")))

    // A driver of another version built something else.
    var updated = first
    updated.driver = 11
    Swag.require((expect store.load(updated)).isEmpty())
}
