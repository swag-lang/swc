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
        let profile = mapFixtureProfile()
        Swag.setParallelComputeProfile(ref profile)
        defer Swag.setParallelComputeProfile(null)
        var trace: Swag.ParallelPlacementTrace
        let tiny = func||() fail { autoGridFixture(3, 3, 1) }
        expect Swag.traceParallelPlacement(ref trace, tiny)
        Swag.require(trace.decided and not trace.attempted and trace.decision.reason == .SmallHostWork)
        autoGridFixture(0, 5, 1)
        Swag.require(parallelAutoComputeStats().state == .Cold)

        let large = func||() fail { autoGridFixture(17, 15, 29) }
        expect Swag.traceParallelPlacement(ref trace, large)
        Swag.require(trace.decided and trace.attempted and trace.decision.placement == .Gpu)
        Swag.require(trace.sourceLine > 0 and Utf8.endsWith(trace.sourceFile, "autogrid.swg"))
        autoGridFixture(1, 247, 0xFFFF_FFFF)
        let actual = parallelAutoComputeStats()
        Swag.require(actual.compute.submissions == 2 and actual.compute.waits == 2)
        Swag.require(actual.compute.pipelinesCreated == 1 and actual.compute.pipelineReuses == 1)
        Swag.require(actual.compute.uploadBytes == 4 * (255 + 247) and actual.compute.readbackBytes == 4 * (255 + 247))
    }

    expect withParallelAutoScope(acquire, run)
    Swag.require(opens == 1)
}
