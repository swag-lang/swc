#global #[Swag.StrictSafety]
#global private

// Refusing scratch after allocating a replacement history bank must leave the previous
// frame intact and let the view advance at a size its existing buffers can hold.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var lighting: EmissiveLighting
    defer lighting.release(gpu)
    Swag.require(expect lighting.prepare(gpu, 48, 48))
    lighting.current = 1
    Swag.require(expect lighting.prepare(gpu, 48, 48))
    let previous = lighting.history[1].surfaces.buffer
    let next     = lighting.history[0].surfaces.buffer
    let scratch  = lighting.radiance.buffer
    let live     = device.liveCount()
    let entries  = device.liveEntries(.Buffer)

    device.bufferBudgetDenial = true
    device.refusedBufferSize  = 64 * 64 * EmissiveLighting.LightBytes
    Swag.require(expect lighting.prepare(gpu, 64, 64))
    Swag.require(lighting.history[1].surfaces.buffer == previous)
    Swag.require(lighting.history[1].size == [48, 48])
    Swag.require(lighting.history[0].surfaces.buffer == next)
    Swag.require(lighting.history[0].size == [45, 45])
    Swag.require(lighting.radiance.buffer == scratch)
    Swag.require(device.liveCount() == live and device.liveEntries(.Buffer) == entries)

    var scene: RayScene
    lighting.advance(ref scene, {}, {})
    let last = lighting.passes[0].constants.previousSize
    Swag.require(last[0] == 48 and last[1] == 48)
    Swag.require(lighting.radianceExtent() == (45 | (45 << 16)))
}

// The two banks and scratch fit in the remaining budget together, even though each plane
// could hold the original grid. The second bank still fits after the first frame uses its share.
#test
{
    const Pixels = 32_u64 * 24
    const Bank   = Pixels * EmissiveLighting.HistoryBytes
    const Work   = Pixels * EmissiveLighting.ScratchBytes
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var lighting: EmissiveLighting
    defer lighting.release(gpu)
    device.memory.heapCount = 1
    device.memory.heaps[0] = {size: 1024 * 1024, budget: 1024 * 1024, usage: 1024 * 1024 - (2 * Bank + Work), deviceLocal: true}
    let heap = ref device.memory.heaps[0]
    Swag.require(expect lighting.prepare(gpu, 64, 48))
    Swag.require(lighting.history[1].size == [32, 24] and lighting.scratchCapacity == Pixels)

    lighting.current = 1
    heap.usage += Bank + Work
    Swag.require(expect lighting.prepare(gpu, 64, 48))
    Swag.require(lighting.history[0].size == [32, 24])
    Swag.require(lighting.history[0].capacity == Pixels and lighting.history[1].capacity == Pixels)

    lighting.current = 0
    heap.usage += Bank
    device.bufferQuota = 0
    Swag.require(expect lighting.prepare(gpu, 64, 48))
    Swag.require(lighting.history[1].size == [32, 24])
}

// Both admission and a device refusal can leave an empty view without an emitter grid.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var lighting: EmissiveLighting
    defer lighting.release(gpu)
    device.memory.heapCount = 1
    device.memory.heaps[0] = {size: 1024, budget: 1024, usage: 1024, deviceLocal: true}
    Swag.require(not expect lighting.prepare(gpu, 64, 48))
    Swag.require(device.bufferQuota == Swag.U32.Max)

    device.memory.heaps[0].usage = 0
    device.bufferQuota          = 1
    device.bufferBudgetDenial   = true
    Swag.require(not expect lighting.prepare(gpu, 64, 48))
    Swag.require(device.liveCount() == 0 and device.liveEntries(.Buffer) == 0)
    Swag.require(not lighting.radiance.buffer.isValid())

    device.bufferBudgetDenial = false
    var propagated = false
    catch
    {
        let prepared = try lighting.prepare(gpu, 64, 48)
        Swag.require(not prepared)
    }
    as error
    {
        propagated = error is Swag.SystemError
    }
    Swag.require(propagated)
}
