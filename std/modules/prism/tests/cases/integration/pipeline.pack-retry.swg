#global private

using Core, Core.Math, Gpu.Vulkan

const LateCompute = #run testStage("recoverCompute", "#[Swag.Shader.Compute(1)] func recoverCompute() {}")

// A compilerless device can recover prepared pipelines when the matching stage packs arrive
// through its shared tier. The queued work does the lookup; the caller adopts finished results.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let root    = emptyTestDirectory("pipeline-pack-retry")
    defer catch Directory.delete(root, recurse: true)
    let source  = Path.combine(root, "baker")
    let baked   = Path.combine(root, "baked")
    let shared  = Path.combine(root, "shared")
    let cache   = Path.combine(root, "local")
    expect Directory.create(baked)
    expect Directory.create(shared)

    var baker: ShaderCache
    baker.open({cook: {tiers: [{path: source}]}})
    let vertex = CoverScreenSwag.wholeText()
    discard expect baker.load({text: vertex, stage: .Vertex})
    discard expect baker.load({text: PaintSwag, stage: .Fragment})
    discard expect baker.load({text: LateCompute, stage: .Compute})
    expect File.duplicate(Path.combine(baked, ShaderToolchainFileName), Path.combine(source, ShaderToolchainFileName))

    let device = expect Prism.openVulkanDevice({validation: true, cacheDirectory: cache,
                                               bakedShaders: baked, sharedShaders: shared, compileShaders: false})
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let readiness = expect cast(Gpu.IPipelineReadiness, gpu)
    let adoption  = expect cast(Gpu.IPipelineAdoption, gpu)

    let compute  = ComputePipelineDesc{shaders: {compute: LateCompute, name: "test.LateCompute"}}
    let graphics = PipelineDesc{shaders: {CoverScreenSwag, PaintSwag, name: "test.LateGraphics"},
                                 cullMode: .None, depthTest: false, depthWrite: false,
                                 attachments: {samples: 1}, pushConstantBytes: #sizeof(Vector4)}
    device.setPipelineConcurrency(0)
    Swag.require(readiness.computePipelineStatus(compute) == .Pending)
    Swag.require(readiness.graphicsPipelineStatus(graphics) == .Pending)
    device.waitForShaderCooks()
    Swag.require(readiness.computePipelineStatus(compute) == .Failed)
    Swag.require(readiness.graphicsPipelineStatus(graphics) == .Failed)

    let packs = expect Directory.enumerateFiles(source)
    var delivered = 0_u32
    for ref pack in packs where Utf8.endsWith(pack.fullName, Cook.Cache.PackExtension)
    {
        let name = unwrap Path.fileName(pack.fullName)
        expect File.duplicate(Path.combine(shared, name), pack.fullName)
        delivered += 1
    }

    Swag.require(delivered == 3)
    let before = device.stats()
    Swag.require(readiness.computePipelineStatus(compute) == .Failed)
    Swag.require(readiness.graphicsPipelineStatus(graphics) == .Failed)
    device.prepareComputePipeline(compute)
    device.preparePipeline(graphics)
    Swag.require(device.stats().preparedPipelines == before.preparedPipelines)
    device.prepareComputePipeline(compute, retryFailed: true)
    device.preparePipeline(graphics, retryFailed: true)
    Swag.require(readiness.computePipelineStatus(compute) == .Pending, "the preparation kept its stale compute failure")
    Swag.require(readiness.graphicsPipelineStatus(graphics) == .Pending, "the preparation kept its stale graphics failure")

    device.prepareComputePipeline(compute, retryFailed: true)
    device.preparePipeline(graphics, retryFailed: true)
    Swag.require(device.stats().preparedPipelines == before.preparedPipelines + 2)
    Swag.require(shadersOf(device).stats().cook.sharedHits == 0)
    device.setPipelineConcurrency(1)
    Threading.waitUntil("the delivered shader packs become drawable", func|readiness, compute = ref compute, graphics = ref graphics|()->bool
    {
        return readiness.computePipelineStatus(deref compute) == .Ready and
               readiness.graphicsPipelineStatus(deref graphics) == .Ready
    })

    device.prepareComputePipeline(compute, retryFailed: true)
    device.preparePipeline(graphics, retryFailed: true)
    Swag.require(device.stats().preparedPipelines == before.preparedPipelines + 2)
    let computeHandle  = adoption.adoptComputePipeline(compute)
    let graphicsHandle = adoption.adoptGraphicsPipeline(graphics)
    Swag.require(computeHandle.isValid() and graphicsHandle.isValid())
    defer
    {
        gpu.destroyPipeline(computeHandle)
        gpu.destroyPipeline(graphicsHandle)
    }

    let target = expect gpu.createTarget({width: 4, height: 4})
    defer gpu.destroyTarget(target)
    var commands: CommandList
    commands.beginPass(target, {0, 0, 0, 1})
    commands.setPipeline(graphicsHandle)
    commands.setPushConstants(Vector4{0, 1, 0, 1})
    commands.draw(3)
    commands.endPass()
    discard expect submitList(gpu, ref commands)
    let image = expect Prism.readTarget(gpu, target)
    Swag.require(image.pixelColor(2, 2).argb == Pixel.Argb.Lime)

    let after = device.stats()
    Swag.require(shadersOf(device).stats().cook.sharedHits == 3)
    Swag.require(after.shaderCompiles == 0 and after.blockingCompiles == 0 and after.awaitedPipelines == 0)
    Swag.require(after.variantMisses == before.variantMisses)
}
