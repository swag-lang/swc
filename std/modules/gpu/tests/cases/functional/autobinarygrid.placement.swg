#global private
#global #[Swag.StrictSafety]

using Core

#test
{
    if Swag.jit()
    {
        return
    }

    var opens:  u32
    var device: maybe *CpuDevice
    defer if let owned = device
    {
        CpuDevice.close(owned)
    }

    let acquire = func|ref opens, ref device|()->ParallelAutoLease fail
    {
        opens += 1
        let opened = try CpuDevice.open({checkShaders: true})
        device = opened
        return {device: opened}
    }

    let run = func||(_: *ParallelAutoScope) fail
    {
        var trace: Swag.ParallelPlacementTrace
        let large = func||() fail { autoBinaryGridFixture(17, 15) }
        expect Swag.traceParallelPlacement(ref trace, large)
        Swag.require(trace.decided and not trace.attempted and trace.decision.reason == .NoProfile)

        var profile = mapFixtureProfile()
        profile.deviceBudgetBytes = 3500
        Swag.setParallelComputeProfile(ref profile)
        defer Swag.setParallelComputeProfile(null)
        expect Swag.traceParallelPlacement(ref trace, large)
        Swag.require(trace.decided and not trace.attempted and trace.decision.reason == .MemoryBudget)
        Swag.require(parallelAutoComputeStats().state == .Cold)

        profile.deviceBudgetBytes = 0
        Swag.setParallelComputeProfile(ref profile)
        let tiny = func||() fail { autoBinaryGridFixture(3, 3) }
        expect Swag.traceParallelPlacement(ref trace, tiny)
        Swag.require(trace.decided and not trace.attempted and trace.decision.reason == .SmallHostWork)
        autoBinaryGridFixture(0, 7)
        Swag.require(parallelAutoComputeStats().state == .Cold)

        expect Swag.traceParallelPlacement(ref trace, large)
        Swag.require(trace.decided and trace.attempted and trace.decision.reason == .GpuCost)
        Swag.require(trace.sourceLine > 0 and Utf8.endsWith(trace.sourceFile, "autobinarygrid.swg"))
        autoBinaryGridFixture(1, 247)
        let stats = parallelAutoComputeStats()
        Swag.require(stats.compute.pipelinesCreated == 1 and stats.compute.pipelineReuses == 1)
        Swag.require(stats.compute.submissions == 2 and stats.compute.waits == 2)
        Swag.require(stats.compute.uploadBytes == 8 * (255 + 247) and stats.compute.readbackBytes == 4 * (255 + 247))
    }

    expect withParallelAutoScope(acquire, run)
    Swag.require(opens == 1)
}

#test
{
    if Swag.jit()
    {
        return
    }

    var opens: u32
    let unavailable = func|ref opens|()->ParallelAutoLease fail
    {
        opens += 1
        fail VulkanStartupError{"No physical device in the fixture", reason: .NoDevice}
    }

    let run = func||(_: *ParallelAutoScope) fail
    {
        let profile = mapFixtureProfile()
        Swag.setParallelComputeProfile(ref profile)
        defer Swag.setParallelComputeProfile(null)
        var trace: Swag.ParallelPlacementTrace
        let large = func||() fail { autoBinaryGridFixture(17, 15) }
        expect Swag.traceParallelPlacement(ref trace, large)
        Swag.require(trace.decided and trace.attempted and trace.decision.reason == .GpuFailed)
        Swag.require(trace.decision.placement == .Cpu and trace.gpuFailure.value() is VulkanStartupError)
        autoBinaryGridFixture(1, 247)
        Swag.require(parallelAutoComputeStats().state == .Unavailable)
        Swag.require(parallelAutoComputeStats().compute.submissions == 0)
    }

    expect withParallelAutoScope(unavailable, run)
    Swag.require(opens == 1)
}
