#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private
#global #[Swag.StrictSafety]

using Core

func verifyVulkanAutoFloat(hardware: bool) fail
{
    if Swag.jit()
    {
        return
    }

    let profile = mapFixtureProfile()
    Swag.setParallelComputeProfile(ref profile)
    defer Swag.setParallelComputeProfile(null)
    let device = try VulkanDevice.open({requireHardwareCompute: hardware, validation: true})
    defer VulkanDevice.close(device)
    let caps      = device.features()
    let supported = caps.float32Rte and caps.float32DenormPreserve and caps.float32SignedZeroInfNanPreserve

    var exercise = func|supported|() fail
    {
        var trace: Swag.ParallelPlacementTrace
        let single = func||() fail { autoFloatFixture(65, false) }
        let pair   = func||() fail { autoFloatFixture(65, true) }
        let grid   = func||() fail { autoFloatGridFixture(17, 13) }
        let grids  = func||() fail { autoFloatBinaryGridFixture(17, 13) }
        let border  = func||() fail { autoFloatBorderFixture(false) }
        let borders = func||() fail { autoFloatBorderFixture(true) }
        let volume  = func||() fail { autoFloatVolumeFixture(5, 7, 9, false) }
        let volumes = func||() fail { autoFloatVolumeFixture(5, 7, 9, true) }
        for map in [single, pair, grid, grids, border, borders, volume, volumes]
        {
            try Swag.traceParallelPlacement(ref trace, map)
            Swag.require(trace.attempted)
            if supported
            {
                Swag.require(trace.decision.placement == .Gpu and trace.decision.reason == .GpuCost)
            }
            else
            {
                Swag.require(trace.decision.placement == .Cpu and trace.decision.reason == .GpuFailed)
                Swag.require(trace.gpuFailure.value() is Errors.BadParameterError)
            }
        }

        Swag.require(parallelAutoComputeStats().compute.submissions == (supported ? 8 : 0))
    }

    if hardware
    {
        try withParallelAutoCompute(exercise, device)
    }
    else
    {
        let acquire = func|device|()->ParallelAutoLease fail { return {device: device} }
        let run = func|ref exercise|(_: *ParallelAutoScope) fail { try exercise() }
        try withParallelAutoScope(acquire, run)
    }
    Swag.require(device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanAutoFloat(false)
}

#[Swag.TestTag("integration.compute.parallel.hardware")]
#test
{
    expect verifyVulkanAutoFloat(true)
}
