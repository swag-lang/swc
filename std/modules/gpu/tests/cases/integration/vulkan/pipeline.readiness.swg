#global private

using Core, Gpu.Vulkan

alias F32x4 = #simd [4] f32

struct PreparedVertex
{
    #[Swag.Shader.Position]
    position: F32x4
}

#[Swag.Shader.Vertex]
func preparedVertex()->PreparedVertex => {[0, 0, 0, 1]}

#[Swag.Shader.Fragment]
func preparedFragment()->F32x4 => [0, 1, 0, 1]

#[Swag.Shader.Compute(1)]
func preparedCompute() {}

// Polling a background job leaves it available for adoption and marks a completed failure
// separately from an unsupported request or a job still waiting for a worker.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect VulkanDevice.open({validation: true, shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device
    let readiness = expect cast(IPipelineReadiness, gpu)
    let adoption  = expect cast(IPipelineAdoption, gpu)
    Swag.require(readiness.computePipelineStatus({}) == .Unavailable)
    Swag.require(readiness.graphicsPipelineStatus({}) == .Unavailable)

    let compute  = ComputePipelineDesc{shaders: {compute: Swag.shaderOf(preparedCompute)}}
    let missing  = ComputePipelineDesc{shaders: {compute: "//@swag missingCompute\n", name: "test.MissingCompute"}}
    let graphics = PipelineDesc{shaders: {vertex: Swag.shaderOf(preparedVertex), fragment: Swag.shaderOf(preparedFragment)},
                                 depthTest: false, depthWrite: false, attachments: {samples: 1, depth: false}}
    var missingGraphics = graphics
    missingGraphics.shaders.fragment = "//@swag missingFragment\n"
    missingGraphics.shaders.name     = "test.MissingFragment"
    let before = device.stats()
    let lanes  = device.pipelineConcurrency()
    device.setPipelineConcurrency(0)
    defer device.setPipelineConcurrency(lanes)

    Swag.require(readiness.computePipelineStatus(compute) == .Pending)
    Swag.require(readiness.computePipelineStatus(missing) == .Pending)
    Swag.require(readiness.graphicsPipelineStatus(graphics) == .Pending)
    Swag.require(readiness.graphicsPipelineStatus(missingGraphics) == .Pending)
    Swag.require(not device.preparedComputeReady(compute))
    Swag.require(not adoption.adoptComputePipeline(compute).isValid())
    Swag.require(not adoption.adoptGraphicsPipeline(graphics).isValid())
    Swag.require(device.stats().preparedPipelines == before.preparedPipelines + 4)

    device.waitForShaderCooks()
    Swag.require(readiness.computePipelineStatus(compute) == .Ready)
    Swag.require(readiness.computePipelineStatus(missing) == .Failed)
    Swag.require(readiness.graphicsPipelineStatus(graphics) == .Ready)
    Swag.require(readiness.graphicsPipelineStatus(missingGraphics) == .Failed)
    Swag.require(device.preparedComputeReady(compute) and not device.preparedComputeReady(missing))

    Swag.require(not adoption.adoptComputePipeline(missing).isValid())
    Swag.require(not adoption.adoptGraphicsPipeline(missingGraphics).isValid())
    let computeHandle  = adoption.adoptComputePipeline(compute)
    let graphicsHandle = adoption.adoptGraphicsPipeline(graphics)
    Swag.require(computeHandle.isValid() and graphicsHandle.isValid())
    defer
    {
        gpu.destroyPipeline(computeHandle)
        gpu.destroyPipeline(graphicsHandle)
    }

    Swag.require((expect device.pipeline(graphicsHandle)).variants.count == 1)
    let after = device.stats()
    Swag.require(after.preparedPipelines == before.preparedPipelines + 4 and after.adoptedPipelines == before.adoptedPipelines + 2)
    Swag.require(after.awaitedPipelines == before.awaitedPipelines and after.blockingCompiles == before.blockingCompiles)
    Swag.require(after.validationMessages == 0)

    if Swag.workerCount()
    {
        var running = compute
        running.shaders.name = "test.RunningCompute"
        var gate = Sync.Event.create()
        let job  = Diagnostics.startGatedCompute(device, running, ref gate)
        scope
        {
            defer
            {
                gate.signal()
                Diagnostics.waitForGatedCompute(job)
            }

            Swag.require(readiness.computePipelineStatus(running) == .Pending)
        }

        Swag.require(readiness.computePipelineStatus(running) == .Ready)
    }
}

func preparationStarted(device: *VulkanDevice)->bool
{
    Sync.scopedLock(ref device.pipelineLock)
    return device.preparedJobs.count == 1 and device.preparedJobs[0].started
}

// Raising a paused limit starts admitted jobs without another enqueue or explicit cook wait.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect VulkanDevice.open({validation: true, shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device
    let readiness = expect cast(IPipelineReadiness, gpu)
    let compute   = ComputePipelineDesc{shaders: {compute: Swag.shaderOf(preparedCompute)}}
    device.setPipelineConcurrency(0)
    Swag.require(readiness.computePipelineStatus(compute) == .Pending and not preparationStarted(device))

    device.setPipelineConcurrency(1)
    Swag.require(preparationStarted(device), "resuming admission left queued preparation without a worker")
    Threading.waitUntil("the queued compute stage becomes ready", func|readiness, compute = ref compute|()->bool
    {
        return readiness.computePipelineStatus(deref compute) == .Ready
    })

    let graphics = PipelineDesc{shaders: {vertex: Swag.shaderOf(preparedVertex), fragment: Swag.shaderOf(preparedFragment)},
                                depthTest: false, depthWrite: false, attachments: {samples: 1, depth: false}}
    device.setPipelineConcurrency(0)
    let material = expect device.queueMaterialPipeline(graphics, essential: true)
    defer gpu.destroyPipeline(material)
    Swag.require(not expect device.materialPipelineReady(material))

    device.setPipelineConcurrency(1)
    Threading.waitUntil("the queued base material becomes drawable", func|device, material|()->bool
    {
        device.publishCompletedPipelines()
        return expect device.materialPipelineReady(material)
    })

    Swag.require(device.stats().validationMessages == 0)
}

// A pipeline whose shaders need no compilation passes before one that compiles, and is the only
// one that a renderer waits for.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect VulkanDevice.open({validation: true, shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device
    let known   = PipelineDesc{shaders: {vertex: Swag.shaderOf(preparedVertex), fragment: Swag.shaderOf(preparedFragment)},
                               depthTest: false, depthWrite: false, attachments: {samples: 1, depth: false}}
    var unknown = known
    unknown.shaders.fragment = "//@swag missingFragment\n"
    unknown.shaders.name     = "test.UnknownFragment"

    device.setPipelineConcurrency(0)
    let compiled = expect device.queueMaterialPipeline(unknown, essential: false)
    defer gpu.destroyPipeline(compiled)
    Threading.waitUntil("the lookup of a missing shader ends", func|device|()->bool => not device.cookJobs[0].lookup.isPending())
    Swag.require(not device.awaitsCachedPipelines(), "a compilation held the picture")

    let cached = expect device.queueMaterialPipeline(known, essential: false)
    defer gpu.destroyPipeline(cached)
    Threading.waitUntil("the lookup of a known shader ends", func|device|()->bool => not device.cookJobs[1].lookup.isPending())
    Swag.require(device.awaitsCachedPipelines())
    scope
    {
        Sync.scopedLock(ref device.pipelineLock)
        Swag.require(device.nextCook(essential: false) == device.cookJobs[1])
        device.waitingCooks.add(device.cookJobs[1])
    }

    device.setPipelineConcurrency(1)
    Threading.waitUntil("the known pipeline is ready", func|device|()->bool => not device.awaitsCachedPipelines())
    Swag.require(expect device.materialPipelineReady(cached))
}

// A lane still active above a reduced limit counts against further admission.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect VulkanDevice.open({validation: true, shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device
    let readiness = expect cast(IPipelineReadiness, gpu)
    let compute   = ComputePipelineDesc{shaders: {compute: Swag.shaderOf(preparedCompute)}}
    device.setPipelineConcurrency(2)
    var occupied: VulkanPreparedPipeline
    var started: bool
    scope
    {
        scope
        {
            Sync.scopedLock(ref device.pipelineLock)
            device.pipelineLanes[1].prepared = ref occupied
        }

        defer
        {
            Sync.scopedLock(ref device.pipelineLock)
            device.pipelineLanes[1].prepared = null
        }

        device.setPipelineConcurrency(1)
        discard readiness.computePipelineStatus(compute)
        started = preparationStarted(device)
    }

    Swag.require(not started, "the running lane outside the new limit was not counted")
    device.setPipelineConcurrency(2)
    Swag.require(preparationStarted(device))
    device.waitForShaderCooks()
    Swag.require(readiness.computePipelineStatus(compute) == .Ready)
    Swag.require(device.stats().validationMessages == 0)
}

struct PipelineAdmissionOrder
{
    rank: u32
    baseRank: u32
    oldestRank: u32
    exactRank: u32
    laterRank: u32
}

impl Gpu.IPipelineObserver for PipelineAdmissionOrder
{
    mtd impl begin(name: string, queued: bool)->u64
    {
        if queued
        {
            .rank += 1
            switch name
            {
            case "base": .baseRank = .rank
            case "oldest": .oldestRank = .rank
            case "exact": .exactRank = .rank
            case "later": .laterRank = .rank
            }
        }

        return 0
    }

    mtd impl finish(_: u64, _: bool) {}
    mtd impl queue(_: PipelineQueueEvent) {}
}

// A base material bypasses the queue. An exact material waits for earlier preparations while
// later preparations stay behind it, even when a completed prepared job is adopted meanwhile.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var order: PipelineAdmissionOrder
    let device = expect VulkanDevice.open({validation: true, shaderFallbacks: false})
    defer VulkanDevice.close(device)
    let gpu: IDevice = device
    let readiness = expect cast(IPipelineReadiness, gpu)
    let adoption  = expect cast(IPipelineAdoption, gpu)
    device.setPipelineConcurrency(0)

    let prebuilt = ComputePipelineDesc{shaders: {compute: Swag.shaderOf(preparedCompute), name: "prebuilt"}}
    device.prepareComputePipeline(prebuilt)
    device.waitForShaderCooks()
    device.observePipelines(ref order)

    var pending = prebuilt
    pending.shaders.name = "oldest"
    device.prepareComputePipeline(pending)
    pending.shaders.name = "older"
    device.prepareComputePipeline(pending)

    var graphics = PipelineDesc{shaders: {vertex: Swag.shaderOf(preparedVertex), fragment: Swag.shaderOf(preparedFragment), name: "exact"},
                                depthTest: false, depthWrite: false, attachments: {samples: 1, depth: false}}
    let exact = expect device.queueMaterialPipeline(graphics)
    defer gpu.destroyPipeline(exact)
    pending.shaders.name = "later"
    device.prepareComputePipeline(pending)
    graphics.shaders.name = "base"
    let base = expect device.queueMaterialPipeline(graphics, essential: true)
    defer gpu.destroyPipeline(base)

    let adopted = adoption.adoptComputePipeline(prebuilt)
    Swag.require(adopted.isValid())
    defer gpu.destroyPipeline(adopted)
    device.setPipelineConcurrency(1)
    Threading.waitUntil("the ordered queue finishes on the pipeline lane", func|readiness, device, exact, base, later = ref pending|()->bool
    {
        device.publishCompletedPipelines()
        return (expect device.materialPipelineReady(exact)) and
               (expect device.materialPipelineReady(base)) and
               readiness.computePipelineStatus(deref later) == .Ready
    })

    Swag.require(order.baseRank == 1 and order.oldestRank == 2 and order.exactRank == 4 and order.laterRank == 5,
                 "newer preparation overtook an earlier pipeline request")
    Swag.require(device.stats().validationMessages == 0)
}
