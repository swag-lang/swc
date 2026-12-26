#global public

using Core

// GPU sprite counts for the last submitted draw of one view.
struct GpuParticleViewStats
{
    public
    {
        available:      bool     // The draw borrowed a GPU particle system.
        live:           u32      // Sprites in the simulation's live list at the time of the draw.
        visible:        u32      // Sprites submitted after view culling and the coverage budget.
        rejected:       u32      // Live sprites omitted by bounds, frustum, zero opacity or the budget.
        budgetRejected: u32      // Subset of rejected sprites omitted by the coverage budget.
        spawnRejected:  u32      // Spawns rejected at capacity in the last submitted simulation step.
        coveragePixels: u32      // Sum charged to the coverage budget in internal pixels, or zero when unlimited.
    }
}

impl Renderer
{
    // Reads the last submitted GPU particle counts for `view`. A draw without a GPU system
    // returns counts with `available` false. Sprites hidden later by depth tests can be visible
    // in the draw list.
    //
    // Waits for the device only when requested. An invalid or destroyed handle or a failed
    // device readback reports an error.
    mtd readGpuParticleStats(view: RenderViewHandle)->GpuParticleViewStats fail
    {
        .finishFrames()
        let state = .stateOf(view)
        if not state
        {
            fail Errors.BadParameterError{"the renderer does not own this view"}
        }

        if not state.gpuParticleStatsAvailable
        {
            return {}
        }

        let source   = state.gpuParticleArguments.buffer
        let size     = Shading.GpuParticleDrawWords * #sizeof(u32)
        let readback = try .device.createBuffer({size: size, usage: .CopyDest, memory: .Readback}, [])
        defer .device.destroyBuffer(readback)

        var commands: CommandList
        commands.barrier(Barrier.ofBuffer(source, .AnyRead, .CopySource))
        commands.copyBuffer(source, 0, readback, 0, size)
        commands.barrier(Barrier.ofBuffer(source, .CopySource, .AnyRead))
        let ticket = try .device.submit({lists: [ref commands]})
        try .device.wait(ticket)
        try .device.invalidateBuffer(readback, 0, size)
        let bytes   = try .device.mapBuffer(readback)
        let words   = cast([*] const u32, bytes.buffer)
        let live    = words[Shading.GpuParticleDrawLive]
        let visible = words[0] / 6
        return {available: true, live: live, visible: visible, rejected: live - visible,
                budgetRejected: words[Shading.GpuParticleDrawBudgetReject], spawnRejected: words[Shading.GpuParticleDrawSpawnReject],
                coveragePixels: words[Shading.GpuParticleDrawCoverage]}
    }
}
