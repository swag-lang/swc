#global private

using Core, Core.Math

// A host can opt into forwarding just this extra service without exposing the concrete backend.
struct PreparingDeviceProxy
{
    using base:  DeviceProxy
    preparation: Gpu.IPipelinePreparation
}

impl IDevice for PreparingDeviceProxy {}

impl Gpu.IPipelinePreparation for PreparingDeviceProxy
{
    mtd impl canCookStage()->bool => .preparation.canCookStage()
    mtd impl prepareGraphics(desc: PipelineDesc)       => .preparation.prepareGraphics(desc)
    mtd impl prepareCompute(desc: ComputePipelineDesc) => .preparation.prepareCompute(desc)
}

func verifyStartup(device: IDevice, prepare = true)
{
    let renderer = expect Renderer.create(device, {preparePipelines: prepare})
    Swag.require(renderer.toneMapPipeline.isValid() and renderer.backgroundPipeline.isValid())
}

// A fresh backend has no prepared jobs. The base proxy supports normal creation and forwards no
// startup service. The opt-in proxy should queue the same fixed jobs as the device exposed directly.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var expected: u32
    for viaProxy in [false, true]
    {
        let device = openTestDevice()
        defer closeTestDevice(device)
        let gpu: IDevice = device
        let service      = expect cast(Gpu.IPipelinePreparation, gpu)
        Swag.require(service.canCookStage())
        var plain                       = DeviceProxy{device: gpu}
        var forwarded                   = PreparingDeviceProxy{base: {device: gpu}, preparation: service}
        let withoutPreparation: IDevice = ref plain
        let withPreparation:    IDevice = ref forwarded
        Swag.require(not (withoutPreparation is Gpu.IPipelinePreparation))
        Swag.require(withPreparation is Gpu.IPipelinePreparation)
        Swag.require(not (withPreparation is VulkanDevice))

        verifyStartup(withoutPreparation)
        verifyStartup(withPreparation, prepare: false)
        Swag.require(device.stats().preparedPipelines == 0)

        verifyStartup(viaProxy ? withPreparation : gpu)
        device.waitForShaderCooks()
        let prepared = device.stats().preparedPipelines
        Swag.require(prepared > 0)
        if viaProxy
        {
            Swag.require(prepared == expected)
        }
        else
        {
            expected = prepared
        }
    }
}

// Reports the adoption calls made by an ordinary view on the forwarding device.
struct AdoptingDeviceProxy
{
    using base: DeviceProxy
    adoption:   Gpu.IPipelineAdoption
    graphics, compute: u32
}

impl IDevice for AdoptingDeviceProxy {}

impl Gpu.IPipelineAdoption for AdoptingDeviceProxy
{
    mtd impl adoptGraphicsPipeline(desc: PipelineDesc)->PipelineHandle
    {
        .graphics += 1
        return .adoption.adoptGraphicsPipeline(desc)
    }

    mtd impl adoptComputePipeline(desc: ComputePipelineDesc)->PipelineHandle
    {
        .compute += 1
        return .adoption.adoptComputePipeline(desc)
    }
}

// A plain device proxy retains synchronous creation. A forwarding view queues its effects with
// the lanes paused and can draw immediately, then adopts both kinds of pipeline on a later frame.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let backend: IDevice = device
    let adoption = expect cast(Gpu.IPipelineAdoption, backend)
    var plain = DeviceProxy{device: backend}
    var forwarded = AdoptingDeviceProxy{base: {device: backend}, adoption: adoption}
    let withoutAdoption: IDevice = ref plain
    let withAdoption: IDevice = ref forwarded
    Swag.require(not (withoutAdoption is Gpu.IPipelineAdoption) and not (withAdoption is VulkanDevice))

    let scene = screenCube()
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let target = expect backend.createTarget({width: 48, height: 48})
    defer backend.destroyTarget(target)
    var reference: Array!{u8}
    for mode in 3
    {
        let gpu = mode == 0 ? withoutAdoption : withAdoption
        var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false},
                                                   deferMaterialPipelines: mode != 1, preparePipelines: false})
        expect renderer.upload(ref scene)
        var settings = renderer.settings
        settings.solarSky.enabled = false
        settings.shadows.enabled = false
        settings.bloom = {intensity: 0.5, levels: 4}
        let view = renderer.createView()
        let request = RenderView{view, camera, target, settings}
        let state = unwrap renderer.stateOf(view)
        if mode == 2
        {
            device.waitForShaderCooks()
            let lanes = device.pipelineConcurrency()
            scope
            {
                device.setPipelineConcurrency(0)
                defer device.setPipelineConcurrency(lanes)
                expect renderer.renderViews(ref world, [request])
                Swag.require(forwarded.graphics > 0 and forwarded.compute > 0)
                Swag.require(not state.post.sourcePipeline.isValid() and not state.post.bloomPipeline.isValid())
            }
            device.waitForShaderCooks()
        }
        else
        {
            Swag.require(not forwarded.graphics and not forwarded.compute)
        }

        expect renderer.renderViews(ref world, [request])
        Swag.require(state.post.sourcePipeline.isValid() and state.post.bloomPipeline.isValid())
        var image = expect Prism.readTarget(gpu, target)
        if mode == 0
        {
            reference = #move image.pixels
        }
        else
        {
            Swag.require(reference.toSlice() == image.pixels.toSlice())
        }
        if mode == 1
        {
            Swag.require(not forwarded.graphics and not forwarded.compute)
        }
    }
}

// Screen-space passes can use a wrapped device's prepared pipelines. The pending fog stages keep
// the whole fog effect out of the first frame and rejoin the ordinary path when ready.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let backend: IDevice = device
    if not ScreenSpaceLighting.supports(backend.features()) or not backend.features().volumeTextures
    {
        reportSkippedCase()
        return
    }

    var plain = DeviceProxy{device: backend}
    var proxy = AdoptingDeviceProxy{base: {device: backend}, adoption: expect cast(Gpu.IPipelineAdoption, backend)}
    let synchronous: IDevice = ref plain
    let forwarding:  IDevice = ref proxy
    let modes: [4] struct {gpu: IDevice, deferred, pausesPipelines: bool} = [
        {backend, false, false}, {synchronous, true, false}, {forwarding, false, false}, {forwarding, true, true},
    ]

    let scene = screenCube()
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let target = expect backend.createTarget({width: 48, height: 48})
    defer backend.destroyTarget(target)
    let background = Vector4{0, 0, 0, 1}
    for mode in modes
    {
        var renderer = expect Renderer.create(mode.gpu, {quality: .Reference, cook: {enabled: false},
                                                          deferMaterialPipelines: mode.deferred, preparePipelines: false})
        expect renderer.upload(ref scene)
        renderer.settings.solarSky.enabled = false
        renderer.settings.shadows.enabled = false
        renderer.settings.headlight = 3
        renderer.settings.screenSpace = {enabled: true, antiAliasing: {enabled: false},
                                         occlusion: {enabled: false}, reflections: {enabled: false},
                                         diffuse: {enabled: false}}
        renderer.settings.volumetricFog = {enabled: true, density: 0.18, maxDistance: 12, slices: 16,
                                           temporalBlend: 1, noiseStrength: 0}
        if mode.pausesPipelines
        {
            device.waitForShaderCooks()
            let lanes = device.pipelineConcurrency()
            scope
            {
                device.setPipelineConcurrency(0)
                defer device.setPipelineConcurrency(lanes)
                expect renderer.render(ref world, camera, target, background)
                Swag.require(proxy.graphics > 0 and proxy.compute > 0, "the wrapped screen-space passes never requested prepared pipelines")
                Swag.require(livePasses(ref renderer, "volumetric fog") == 0)
                Swag.require(livePasses(ref renderer, "volumetric fog composite") == 0)
                Swag.require(livePasses(ref renderer, "output") == 1)
            }
            device.waitForShaderCooks()
        }
        else
        {
            expect renderer.render(ref world, camera, target, background)
            Swag.require(livePasses(ref renderer, "volumetric fog") == 1)
            Swag.require(not proxy.graphics and not proxy.compute)
        }

        expect renderer.render(ref world, camera, target, background)
        Swag.require(livePasses(ref renderer, "volumetric fog") == 1)
        Swag.require(livePasses(ref renderer, "volumetric fog composite") == 1)
        Swag.require(livePasses(ref renderer, "volumetric fog integration") == 1)
        Swag.require(livePasses(ref renderer, "output") == 1)
    }
}

// A renderer can admit its visibility resolve and small-triangle passes as the pipelines arrive
// through a forwarding device. While they are pending, the resident scene still draws.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let backend: IDevice = device
    let features = backend.features()
    if not features.primitiveIds or not features.storageBuffers or not features.compute
    {
        reportSkippedCase()
        return
    }

    var proxy = AdoptingDeviceProxy{base: {device: backend}, adoption: expect cast(Gpu.IPipelineAdoption, backend)}
    let gpu: IDevice = ref proxy
    let scene = screenCube()
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let target = expect gpu.createTarget({width: 48, height: 48})
    defer gpu.destroyTarget(target)
    let background = Vector4{0, 0, 0, 1}
    let software = features.indirect and features.fragmentInt64Atomics and
                   features.maxPushConstantBytes >= #sizeof(Shading.VisibilityResolvePush)

    for deferred in [false, true]
    {
        var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false},
                                                    deferMaterialPipelines: deferred, preparePipelines: false})
        renderer.settings.samples          = 1
        renderer.settings.visibilityBuffer = true
        renderer.settings.softwareRaster   = software
        renderer.settings.gpuCulling       = false
        renderer.settings.solarSky.enabled = false
        renderer.settings.shadows.enabled  = false
        renderer.visibilityRaster.smallPixels = 1 << 20
        expect renderer.upload(ref scene)

        if deferred
        {
            device.waitForShaderCooks()
            let lanes = device.pipelineConcurrency()
            scope
            {
                device.setPipelineConcurrency(0)
                defer device.setPipelineConcurrency(lanes)
                expect renderer.render(ref world, camera, target, background)
                Swag.require(proxy.compute > 0, "wrapped visibility never requested the classification pipelines")
                Swag.require(livePasses(ref renderer, "visibility classify") == 0)
                Swag.require(livePasses(ref renderer, "visibility raster") == 0)
                Swag.require(livePasses(ref renderer, "forward") == 1 and renderer.drawnTriangles > 0)
                Swag.require(livePasses(ref renderer, "output") == 1)
            }

            // Each missing stage is queued on demand in order.
            for _ in 3 + (software ? 7 : 0)
            {
                device.waitForShaderCooks()
                expect renderer.render(ref world, camera, target, background)
                if renderer.visibilityTiles.ready() and (not software or renderer.visibilityRaster.ready())
                {
                    break
                }
            }

            Swag.require(not software or proxy.graphics > 0)
        }
        else
        {
            expect renderer.render(ref world, camera, target, background)
            Swag.require(not proxy.graphics and not proxy.compute)
        }

        Swag.require(livePasses(ref renderer, "visibility classify") == 1)
        Swag.require(livePasses(ref renderer, "visibility raster") == (software ? 1 : 0))
        Swag.require(livePasses(ref renderer, "output") == 1)
    }
}
