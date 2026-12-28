#global private

using Core

#test
{
    if Swag.jit()
    {
        return
    }

    var opens: u32
    let acquire = func|ref opens|()->ParallelAutoLease fail
    {
        opens += 1
        let device = try CpuDevice.open({checkShaders: true})
        return {device, func|device|() { CpuDevice.close(device) }}
    }

    let run = func||(_: *ParallelAutoScope) fail
    {
        let single = func||() fail { autoFloatFixture(65, false) }
        let pair   = func||() fail { autoFloatFixture(65, true) }
        var trace: Swag.ParallelPlacementTrace
        try Swag.traceParallelPlacement(ref trace, pair)
        Swag.require(trace.decided and not trace.attempted and trace.decision.reason == .NoProfile)

        var profile = mapFixtureProfile()
        profile.deviceBudgetBytes = 65 * 12
        Swag.setParallelComputeProfile(ref profile)
        defer Swag.setParallelComputeProfile(null)
        let tiny = func||() fail { autoFloatFixture(7, false) }
        try Swag.traceParallelPlacement(ref trace, tiny)
        Swag.require(not trace.attempted and trace.decision.reason == .SmallHostWork)
        try Swag.traceParallelPlacement(ref trace, pair)
        Swag.require(not trace.attempted and trace.decision.reason == .MemoryBudget)
        Swag.require(parallelAutoComputeStats().state == .Cold)

        try Swag.traceParallelPlacement(ref trace, single)
        Swag.require(trace.attempted and trace.decision.reason == .GpuCost)
        profile.deviceBudgetBytes = 65 * 16
        Swag.setParallelComputeProfile(ref profile)
        try Swag.traceParallelPlacement(ref trace, pair)
        Swag.require(trace.attempted and trace.decision.reason == .GpuCost)
        autoFloatFixture(64, true)
        let stats = parallelAutoComputeStats()
        Swag.require(stats.compute.pipelinesCreated == 2 and stats.compute.pipelineReuses == 1)
        Swag.require(stats.compute.submissions == 3 and stats.compute.waits == 3)
        Swag.require(stats.compute.uploadBytes == 4 * (65 + 2 * (65 + 64)))
        Swag.require(stats.compute.readbackBytes == 4 * (65 + 65 + 64))
    }

    expect withParallelAutoScope(acquire, run)
    Swag.require(opens == 1)
}
