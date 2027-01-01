#test
{
    let profile = Swag.ComputeProfile{nativeUnitsPerMs: 1_000_000, gpuUnitsPerMs: 100_000_000,
                                      uploadBytesPerMs: 100_000_000, downloadBytesPerMs: 100_000_000,
                                      startupUs: 5_000, pipelineUs: 1_000, submitWaitUs: 10,
                                      smallHostUnits: 64, deviceBudgetBytes: 32_000_000}
    let tiny = Swag.ComputeWork{nativeUnits: 13, gpuUnits: 13, uploadBytes: 52, downloadBytes: 52, gpuLegal: true}
    Swag.require(Swag.chooseCompute(.Cpu, tiny, ref profile).reason == .RequestedCpu)
    Swag.require(Swag.chooseCompute(.Gpu, tiny).reason == .RequestedGpu)
    Swag.require(Swag.chooseCompute(.Auto, tiny).reason == .NoProfile)
    Swag.require(Swag.chooseCompute(.Auto, tiny, ref profile).reason == .SmallHostWork)
    let outputOnly = Swag.ComputeWork{nativeUnits: 13, gpuUnits: 13, downloadBytes: 52, gpuLegal: true}
    Swag.require(Swag.chooseCompute(.Auto, outputOnly, ref profile).reason == .SmallHostWork)

    var work = Swag.ComputeWork{nativeUnits: 1_000_000, gpuUnits: 1_000_000, uploadBytes: 4_000_000,
                                downloadBytes: 4_000_000, deviceBytes: 8_000_000,
                                pipelineMisses: 1, gpuLegal: true}
    let cold = Swag.chooseCompute(.Auto, work, ref profile)
    Swag.require(cold.placement == .Cpu and cold.reason == .NativeCost)
    Swag.require(cold.nativeUs == 1_000.0 and cold.gpuUs == 6_100.0)

    work.deviceOpen     = true
    work.pipelineMisses = 0
    work.uploadBytes    = 0
    work.downloadBytes  = 0
    let resident = Swag.chooseCompute(.Auto, work, ref profile)
    Swag.require(resident.placement == .Gpu and resident.reason == .GpuCost and resident.gpuUs == 20.0)
    work.deviceBytes = 33_000_000
    Swag.require(Swag.chooseCompute(.Auto, work, ref profile).reason == .MemoryBudget)
    work.gpuLegal = false
    Swag.require(Swag.chooseCompute(.Auto, work, ref profile).reason == .Unsupported)
}

#test
{
    var profile = Swag.ComputeProfile{nativeUnitsPerMs: 100, gpuUnitsPerMs: 100, submitWaitUs: 1}
    var work    = Swag.ComputeWork{nativeUnits: 100, gpuUnits: 75, gpuLegal: true}
    Swag.require(Swag.chooseCompute(.Auto, work, ref profile).placement == .Gpu)
    work.gpuUnits        = 80
    profile.submitWaitUs = 0
    let boundary = Swag.chooseCompute(.Auto, work, ref profile)
    Swag.require(boundary.reason == .NativeCost and boundary.nativeUs == 1_000.0 and boundary.gpuUs == 800.0)
    work.gpuUnits = 79
    Swag.require(Swag.chooseCompute(.Auto, work, ref profile).reason == .GpuCost)
    work.gpuUnits = 85
    Swag.require(Swag.chooseCompute(.Auto, work, ref profile).reason == .NativeCost)
    work.uploadBytes = 1
    Swag.require(Swag.chooseCompute(.Auto, work, ref profile).reason == .MissingTiming)
    profile.uploadBytesPerMs = 100
    Swag.require(Swag.chooseCompute(.Auto, work, ref profile).reason == .NativeCost)
}

// Explicit requests do not validate device eligibility or require a timing profile.
#test
{
    let work      = Swag.ComputeWork{gpuLegal: false}
    let requested = Swag.chooseCompute(.Gpu, work)
    Swag.require(requested.placement == .Gpu and requested.reason == .RequestedGpu)
    Swag.require(requested.nativeUs == 0.0 and requested.gpuUs == 0.0)

    let profile   = Swag.ComputeProfile{nativeUnitsPerMs: 100, gpuUnitsPerMs: 100}
    let automatic = Swag.chooseCompute(.Auto, work, ref profile)
    Swag.require(automatic.placement == .Cpu and automatic.reason == .Unsupported)
    Swag.require(automatic.nativeUs == 0.0 and automatic.gpuUs == 0.0)
}
