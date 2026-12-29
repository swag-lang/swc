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
