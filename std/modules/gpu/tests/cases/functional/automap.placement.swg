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
        Swag.setParallelFillProfile(ref profile)
        defer Swag.setParallelComputeProfile(null)
        var trace: Swag.ParallelPlacementTrace
        let single = func||() fail { autoMapFixture(147, 9) }
        expect Swag.traceParallelPlacement(ref trace, single)
        Swag.require(trace.decided and trace.decision.reason == .NoProfile and not trace.attempted)
        Swag.require(parallelAutoComputeStats().state == .Cold)

        Swag.setParallelComputeProfile(ref profile)
        let bypass = func||() fail { autoMapFixture(147, 9, cpu: true) }
        expect Swag.traceParallelPlacement(ref trace, bypass)
        Swag.require(not trace.decided)
        let tiny = func||() fail { autoMapFixture(13, 9) }
        expect Swag.traceParallelPlacement(ref trace, tiny)
        Swag.require(trace.decided and trace.decision.reason == .SmallHostWork and not trace.attempted)
        autoMapFixture(0, 9)
        Swag.require(parallelAutoComputeStats().state == .Cold)

        expect Swag.traceParallelPlacement(ref trace, single)
        Swag.require(trace.decision.placement == .Gpu and trace.decision.reason == .GpuCost and trace.attempted)
        Swag.require(trace.sourceLine > 0 and Utf8.endsWith(trace.sourceFile, "automap.swg"))
        autoMapFixture(219, 0xFFFF_FFFF)
        let actual = parallelAutoComputeStats()
        Swag.require(actual.deviceName == "SoftGpu CPU" and actual.compute.submissions == 2 and actual.compute.waits == 2)
        Swag.require(actual.compute.pipelinesCreated == 1 and actual.compute.pipelineReuses == 1)
        Swag.require(actual.compute.uploadBytes == 4 * (147 + 219) and actual.compute.readbackBytes == 4 * (147 + 219))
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

    var rejected: u32
    let unavailable = func|ref rejected|()->ParallelAutoLease fail
    {
        rejected += 1
        fail VulkanStartupError{"No physical device in the fixture", reason: .NoDevice}
    }

    let run = func||(_: *ParallelAutoScope) fail
    {
        let profile = mapFixtureProfile()
        Swag.setParallelComputeProfile(ref profile)
        defer Swag.setParallelComputeProfile(null)

        var trace: Swag.ParallelPlacementTrace
        let execute = func||() fail { autoMapFixture(147, 3) }
        expect Swag.traceParallelPlacement(ref trace, execute)
        Swag.require(trace.decided and trace.decision.placement == .Cpu and trace.decision.reason == .GpuFailed)
        Swag.require(trace.attempted and trace.gpuFailure.value() is VulkanStartupError)
        autoMapFixture(219, 7)
        let actual = parallelAutoComputeStats()
        Swag.require(actual.state == .Unavailable and actual.compute.submissions == 0)
    }

    expect withParallelAutoScope(unavailable, run)
    Swag.require(rejected == 1)
}
