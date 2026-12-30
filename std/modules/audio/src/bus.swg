using Core, Core.Errors, Swag

// Groups voices in a controllable submix.
//
// Route one or more [[Audio.Voice]] instances through a bus with
// [[Audio.Voice.setRouting]]. Volume changes apply to every routed voice. Buses
// may target a parent bus to form a mixing graph.
public struct Bus
{
    public readonly
    {
        channelCount: u32            // Number of channels mixed by this bus.
        parent:       maybe *Bus     // Parent bus, or `null` for the mastering output.
    }

    internal
    {
        late allocationAllocator: IAllocator     // Allocator that owns this bus.
        handle: maybe *void     // Backend-owned submix handle.
    }
}

impl Bus
{
    mtd destroyNative()
    {
        g_Driver.backend!.destroyBus(me)
        .handle = null
    }
}

public impl Bus
{
    // Creates a bus with the requested channel count.
    //
    // When `parent` is non-null, this bus sends its output to that bus;
    // otherwise it sends to the mastering output. The caller owns the returned
    // allocation and must eventually call [[Audio.Bus.destroy]]. The parent
    // must outlive this bus. Success returns a non-null pointer.
    func create(channelCount: u32, parent: maybe *Bus = null)->*Bus fail
        where g_Driver keeps parent
    {
        if not g_Driver.isCreated
        {
            fail BadParameterError{"audio engine is not created"}
        }

        if channelCount == 0
        {
            fail BadParameterError{"bus channel count must be greater than zero"}
        }

        if parent and not parent.handle
        {
            fail BadParameterError{"parent bus is not valid"}
        }

        let allocator = g_Driver.allocationAllocator
        let bus       = Memory.new!{Bus}(allocator)
        bus.allocationAllocator = allocator
        defer #fail Memory.delete(bus, allocator)
        try g_Driver.backend!.createBus(bus, channelCount, parent)
        bus.channelCount = channelCount
        bus.parent       = parent

        Sync.scopedLock(ref g_Driver.mutexBuses)
        g_Driver.buses.add(bus)
        return bus
    }

    // Destroys the native submix and frees this bus immediately.
    //
    // Voices and child buses must be rerouted or destroyed first. The pointer
    // is invalid after this method returns.
    mtd destroy()
        where ends me
        where drops Bus
    {
        .destroyNative()

        Sync.scopedLock(ref g_Driver.mutexBuses)

        // Preserve creation order: shutdown releases children before their parents.
        let index = Slice.findLinear(g_Driver.buses.toSlice(), me)
        if index != Swag.U64.Max
        {
            g_Driver.buses.removeAtOrdered(index)
        }

        let allocator = .allocationAllocator
        Memory.delete(me, allocator)
    }

    // Sets this bus's linear gain.
    //
    // Finite `volume` values are clamped to the range `0` through `1`; non-finite values fail
    // with [[Core.Errors.BadParameterError]]. `batchId` is forwarded to backends that support
    // deferred operation sets.
    mtd setVolume(volume: f32, batchId: u32 = 0) fail
    {
        if not .handle
        {
            fail BadParameterError{"bus is not valid"}
        }

        if not Math.isFinite(volume)
        {
            fail BadParameterError{"bus volume must be finite"}
        }

        try g_Driver.backend!.setVolume(.handle, Math.clamp(volume, 0, 1), batchId)
    }

    // Returns this bus's current linear gain.
    mtd volume()->f32 fail
    {
        if not .handle
        {
            fail BadParameterError{"bus is not valid"}
        }

        return g_Driver.backend!.volume(.handle)
    }

    // Sets the bus gain in decibels.
    //
    // `batchId` is forwarded to backends that support deferred operation sets.
    mtd setVolumeDb(decibels: f32, batchId: u32 = 0)->void fail => try .setVolume(decibelsToLinearGain(decibels), batchId)

    // Returns the current bus gain in decibels.
    mtd volumeDb()->f32 fail => linearGainToDecibels(try .volume())
}
