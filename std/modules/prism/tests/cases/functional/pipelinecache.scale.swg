#global private
using Core

// A world may encounter more pipeline permutations than fit in the sort key's grouping hint.
// Entries and aliases beyond that boundary keep their full indices and survive a cache release.
#[Swag.TestTag("stress")]
#test
{
    const Boundary = 16_384_u32
    const NextLeaf = 65_536_u32
    var cache: PipelineCache
    for index in NextLeaf + 2
    {
        let key = ShaderKey{bits: cast(u64, index)}
        Swag.require(cache.add(key, {}) == index)
    }
    for index in [0_u32, 255, 256, Boundary - 1, Boundary, Boundary + 1, NextLeaf - 1, NextLeaf, NextLeaf + 1]
    {
        let key = ShaderKey{bits: cast(u64, index)}
        Swag.require(cache.find(key) == index and cache.key(index).bits == key.bits)
        Swag.require(cache.canonicalIndex(index) == index)
    }
    let aliasIndex = cache.add(ShaderKey{bits: 1_u64 << 60}, {}, Boundary)
    Swag.require(aliasIndex == NextLeaf + 2 and cache.canonicalIndex(aliasIndex) == Boundary)
    Swag.require(cache.handle(aliasIndex).id == cache.handle(Boundary).id)

    // Equal low sort-key bits never merge different full pipeline indices into one draw.
    let first = DrawPipelines{shading: 0}
    let second = DrawPipelines{shading: Boundary}
    Swag.require((cast(u64, first.shading) & Renderer.PipelineMask) == (cast(u64, second.shading) & Renderer.PipelineMask))
    Swag.require(not sameInstanceDraw(ref first, ref second))

    var device: RecordingDevice
    let gpu: IDevice = ref device
    cache.release(gpu)
    Swag.require(cache.count() == 0 and cache.find({bits: Boundary}) == PipelineCache.Missing)
    Swag.require(cache.add({bits: Boundary}, {}) == 0 and cache.find({bits: Boundary}) == 0)
}

// A recording thread keeps reading both an in-place and an overflow block while the owner
// adds entries and publishes another directory path.
#[Swag.TestTag("stress")]
#test
{
    const FirstOverflow = 16_384_u32
    const NextLeaf = 65_536_u32
    var cache: PipelineCache
    for index in FirstOverflow + 1
    {
        discard cache.add({bits: index}, {cast(u64, index + 1)})
    }

    var executor: Swag.Executor
    var ready = Sync.Event.create()
    var stop: Swag.AtomicValue!{u32}
    var reads = 0_u64
    let work = Memory.new!{Swag.Work}()
    executor.start("Pipeline reader")
    defer
    {
        stop.storeRelease(1)
        work.wait()
        executor.close()
        Memory.delete(work)
    }
    work.submit(func|cache = ref cache, ready = ref ready, stop = ref stop, reads = ref reads|()
    {
        Swag.require(cache.handle(0).id == 1 and cache.handle(FirstOverflow).id == FirstOverflow + 1)
        deref reads += 1
        ready.signal()
        while not stop.loadAcquire()
        {
            Swag.require(cache.handle(0).id == 1 and cache.handle(FirstOverflow).id == FirstOverflow + 1)
            deref reads += 1
        }
    }, executor: ref executor)
    ready.wait()
    for index in FirstOverflow + 1 to NextLeaf
    {
        discard cache.add({bits: index}, {cast(u64, index + 1)})
    }
    stop.storeRelease(1)
    work.wait()
    Swag.require(reads > 0 and cache.handle(NextLeaf).id == NextLeaf + 1)
}

// A visibility material record and the original resolve never alias in the pipeline cache.
#test
{
    var cache: PipelineCache
    let resolve = ShaderKey.forPass(1, .VisibilityResolve, false, false)
    var surface = resolve
    surface.storedSurface = true
    let first = cache.add(resolve, {})
    let second = cache.add(surface, {})
    Swag.require(first != second and cache.find(resolve) == first and cache.find(surface) == second)
    Swag.require(not resolve.matches(surface) and surface.fallback().storedSurface)
    Swag.require(resolve.sharesLook(surface) and not surface.sharesLook(resolve))
}
