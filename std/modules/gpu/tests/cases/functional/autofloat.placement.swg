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
        let single = func||() fail { autoFloatFixture(65, false) }
        let pair   = func||() fail { autoFloatFixture(65, true) }
        let volume = func||() fail { autoFloatVolumeFixture(5, 7, 9, false) }
        let volumes = func||() fail { autoFloatVolumeFixture(5, 7, 9, true) }
        var trace: Swag.ParallelPlacementTrace
        try Swag.traceParallelPlacement(ref trace, pair)
        Swag.require(trace.decided and not trace.attempted and trace.decision.reason == .NoProfile)

        let grid = func||() fail { autoFloatGridFixture(17, 13) }
        try Swag.traceParallelPlacement(ref trace, grid)
        Swag.require(not trace.attempted and trace.decision.reason == .NoProfile)

        let grids = func||() fail { autoFloatBinaryGridFixture(17, 13) }
        try Swag.traceParallelPlacement(ref trace, grids)
        Swag.require(not trace.attempted and trace.decision.reason == .NoProfile)

        try Swag.traceParallelPlacement(ref trace, volumes)
        Swag.require(not trace.attempted and trace.decision.reason == .NoProfile)

        var profile = mapFixtureProfile()
        profile.deviceBudgetBytes = 65 * 12
        Swag.setParallelComputeProfile(ref profile)
        defer Swag.setParallelComputeProfile(null)
        let tiny = func||() fail { autoFloatFixture(7, false) }
        try Swag.traceParallelPlacement(ref trace, tiny)
        Swag.require(not trace.attempted and trace.decision.reason == .SmallHostWork)
        try Swag.traceParallelPlacement(ref trace, pair)
        Swag.require(not trace.attempted and trace.decision.reason == .MemoryBudget)
        try Swag.traceParallelPlacement(ref trace, grid)
        Swag.require(not trace.attempted and trace.decision.reason == .MemoryBudget)
        let small = func||() fail { autoFloatGridFixture(3, 3) }
        try Swag.traceParallelPlacement(ref trace, small)
        Swag.require(not trace.attempted and trace.decision.reason == .SmallHostWork)
        let smallPair = func||() fail { autoFloatBinaryGridFixture(3, 3) }
        try Swag.traceParallelPlacement(ref trace, smallPair)
        Swag.require(not trace.attempted and trace.decision.reason == .SmallHostWork)
        let thin = func||() fail { autoFloatVolumeFixture(2, 2, 2, false) }
        try Swag.traceParallelPlacement(ref trace, thin)
        Swag.require(not trace.attempted and trace.decision.reason == .SmallHostWork)
        autoFloatVolumeFixture(5, 7, 0, true)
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

        profile.deviceBudgetBytes = 0
        Swag.setParallelComputeProfile(ref profile)
        try Swag.traceParallelPlacement(ref trace, grid)
        Swag.require(trace.attempted and trace.decision.reason == .GpuCost)
        Swag.require(trace.sourceLine > 0 and Utf8.endsWith(trace.sourceFile, "autofloat.swg"))
        autoFloatGridFixture(1, 19)
        autoFloatGridFixture(23, 1)
        let after = parallelAutoComputeStats()
        Swag.require(after.compute.pipelinesCreated == 3 and after.compute.pipelineReuses == 3)
        Swag.require(after.compute.submissions == 6 and after.compute.waits == 6)
        let bytes = 4 * (17 * 13 + 19 + 23)
        Swag.require(after.compute.uploadBytes - stats.compute.uploadBytes == bytes)
        Swag.require(after.compute.readbackBytes - stats.compute.readbackBytes == bytes)

        // One input fits at twelve bytes per cell. The second requires another upload.
        profile.deviceBudgetBytes = 17 * 13 * 12
        Swag.setParallelComputeProfile(ref profile)
        try Swag.traceParallelPlacement(ref trace, grids)
        Swag.require(not trace.attempted and trace.decision.reason == .MemoryBudget)
        profile.deviceBudgetBytes = 17 * 13 * 16
        Swag.setParallelComputeProfile(ref profile)
        try Swag.traceParallelPlacement(ref trace, grids)
        Swag.require(trace.attempted and trace.decision.reason == .GpuCost)
        autoFloatBinaryGridFixture(1, 19)
        autoFloatBinaryGridFixture(23, 1)
        let binary = parallelAutoComputeStats()
        Swag.require(binary.compute.pipelinesCreated == 4 and binary.compute.pipelineReuses == 5)
        Swag.require(binary.compute.submissions == 9 and binary.compute.waits == 9)
        Swag.require(binary.compute.uploadBytes - after.compute.uploadBytes == 2 * bytes)
        Swag.require(binary.compute.readbackBytes - after.compute.readbackBytes == bytes)

        autoFloatBorderFixture(false)
        autoFloatBorderFixture(true)
        let borders = parallelAutoComputeStats()
        Swag.require(borders.compute.submissions == 11 and borders.compute.waits == 11)
        Swag.require(borders.compute.uploadBytes - binary.compute.uploadBytes == 3 * 17 * 13 * 4)
        Swag.require(borders.compute.readbackBytes - binary.compute.readbackBytes == 2 * 17 * 13 * 4)

        const Cells = 5 * 7 * 9
        profile.deviceBudgetBytes = Cells * 12
        Swag.setParallelComputeProfile(ref profile)
        try Swag.traceParallelPlacement(ref trace, volumes)
        Swag.require(not trace.attempted and trace.decision.reason == .MemoryBudget)
        try Swag.traceParallelPlacement(ref trace, volume)
        Swag.require(trace.attempted and trace.decision.reason == .GpuCost)
        profile.deviceBudgetBytes = Cells * 16
        Swag.setParallelComputeProfile(ref profile)
        try Swag.traceParallelPlacement(ref trace, volumes)
        Swag.require(trace.attempted and trace.decision.reason == .GpuCost)
        autoFloatVolumeFixture(1, 1, 17, true)
        let final = parallelAutoComputeStats()
        Swag.require(final.compute.pipelinesCreated == borders.compute.pipelinesCreated + 2)
        Swag.require(final.compute.pipelineReuses == borders.compute.pipelineReuses + 1)
        Swag.require(final.compute.submissions == 14 and final.compute.waits == 14)
        Swag.require(final.compute.uploadBytes - borders.compute.uploadBytes == 4 * (3 * Cells + 2 * 17))
        Swag.require(final.compute.readbackBytes - borders.compute.readbackBytes == 4 * (2 * Cells + 17))
    }

    expect withParallelAutoScope(acquire, run)
    Swag.require(opens == 1)
}
