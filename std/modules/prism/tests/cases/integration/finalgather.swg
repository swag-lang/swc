#global #[Swag.StrictSafety]
#global private

using Core.Math, Gpu.Vulkan

// Keep one renderer and one target while switching between the two diffuse estimators
// and the diagnostic images. The odd viewport leaves partial tiles on both axes.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().rayQuery or not GlobalIllumination.isSupported(gpu)
    {
        reportSkippedCase()
        return
    }

    let scene = expect Scene.load(testFixturePath("courtyard-porch.glb"))
    var camera: OrbitCamera
    Swag.require(camera.fitScene(ref scene, 0))
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(gpu, {quality: .High})
    Swag.require(renderer.settings.screenSpace.diffuse.finalGather == .Adaptive)
    renderer.settings.resolution.dynamic   = false
    renderer.settings.autoExposure.enabled = false
    renderer.settings.solarSky.enabled     = false
    expect renderer.setEnvironment(giSky(), GiSkyOptions)
    expect renderer.upload(ref scene)
    let target = expect gpu.createTarget({width: 193, height: 145})
    defer gpu.destroyTarget(target)

    func boundResource(screen: *const ScreenSpaceLighting, pipeline: PipelineHandle, offset: u64, kind: ScreenBindingKind = .Texture)->GraphResource
    {
        for ref dispatch in screen.dispatches where dispatch.pipeline == pipeline
        {
            for i in dispatch.bindingCount
            {
                let binding = dispatch.bindings[i]
                if binding.word == offset / 4 and binding.kind == kind
                {
                    return binding.resource
                }
            }
        }

        return {}
    }

    const Modes: [5] FinalGatherMode = [.Adaptive, .Confidence, .VisibilityError, .Adaptive, .Off]
    var cache: BufferHandle
    for mode in Modes
    {
        renderer.settings.screenSpace.diffuse.finalGather = mode
        let stamp = renderer.viewState.screenSpace.surfaceFrame
        for frame in 4
        {
            expect renderer.render(ref world, camera, target, {})
            if mode == .Adaptive
            {
                // Both the first frame and a return from diagnostics must
                // seed a new atlas before the filter can read any probes.
                let lighting = ref renderer.viewState.screenSpace
                const History = #offsetof(Shading.GatherPush.history)
                const Params  = #offsetof(Shading.GatherPush.params)
                let previous = boundResource(lighting, lighting.gatherPipeline, History)
                let traced   = boundResource(lighting, lighting.gatherPipeline, History + 4, .Storage)
                let filtered = boundResource(lighting, lighting.probeFilterPipeline, #offsetof(Shading.GatherFilterPush.source))
                let light    = boundResource(lighting, lighting.probeProjectPipeline, #offsetof(Shading.GatherFilterPush.source))
                let projected = boundResource(lighting, lighting.probeProjectPipeline, #offsetof(Shading.GatherFilterPush.destination), .Storage)
                let source   = boundResource(lighting, lighting.gatherFilterPipeline, #offsetof(Shading.GatherFilterPush.source))
                let placed   = boundResource(lighting, lighting.gatherPlacementPipeline, Params, .Storage)
                let records  = boundResource(lighting, lighting.gatherPipeline, Params)
                let prior    = boundResource(lighting, lighting.gatherPipeline, Params + 12)
                Swag.check(placed.isValid() and placed.id == records.id and placed.id != prior.id)
                Swag.check(traced.isValid() and traced.id == filtered.id)
                Swag.check(light.isValid() and light.id != traced.id and light.id != previous.id)
                Swag.check(projected.isValid() and projected.id == source.id)
                Swag.check(previous.isValid() == (frame != 0) and prior.isValid() == (frame != 0))
            }
        }

        // The two banks belong to the view. Switching to diagnostics,
        // changing resolution and resuming gathering must not reallocate
        // them or reuse a previous frame stamp after a gap.
        let screen = ref renderer.viewState.screenSpace
        Swag.check(screen.surfaceFrame == stamp + 4)
        Swag.require(screen.surfaceCache.isValid() and screen.surfaceEntry.isValid())
        if cache.isValid()
        {
            Swag.check(screen.surfaceCache == cache)
        }

        cache = screen.surfaceCache
        let diagnostic = mode == .Confidence or mode == .VisibilityError
        Swag.check((livePasses(ref renderer, "adaptive final gather") > 0) == (mode == .Adaptive))
        Swag.check((livePasses(ref renderer, "screen probe placement") > 0) == (mode == .Adaptive))
        Swag.check((livePasses(ref renderer, "screen probe interpolation") > 0) == (mode == .Adaptive))
        Swag.check((livePasses(ref renderer, "probe visibility diagnostics") > 0) == diagnostic)

        if mode == .Adaptive
        {
            // The denoiser covers the entire odd-sized output for both
            // signal resolutions. Its ramp follows the world volume.
            let gather = screen.temporalPipelines[cast(u32, ScreenTemporalSignal.Gather)]

            let spatial = boundResource(screen, screen.gatherFilterPipeline, #offsetof(Shading.GatherFilterPush.destination), .Storage)
            let signal  = boundResource(screen, gather, #offsetof(Shading.TemporalPush.current))
            Swag.check(spatial.isValid() and spatial.id == signal.id)
            var found = false
            for ref dispatch in screen.dispatches where dispatch.pipeline == gather
            {
                Swag.check(dispatch.groupsX == 13 and dispatch.groupsY == 19)
                let age = dispatch.constants[#offsetof(Shading.TemporalPush.probeAge) / 4]
                Swag.check(age > 0 and age == screen.probes.age)
                found = true
            }

            Swag.check(found)
        }

        // The middle of the floor has a clear view of several world probes.
        // In the verification image, the traced visibility is carried by blue.
        let image = expect Prism.readTarget(gpu, target)
        var red, blue: u32
        for y in 112 until 132
        {
            for x in 76 until 116
            {
                let color = image.pixelColor(x, y)
                red  += color.r
                blue += color.b
            }
        }

        if mode == .VisibilityError
        {
            Swag.check(blue > red)
            renderer.settings.screenSpace.diffuse.resolution = .Full
        }
        else
        {
            Swag.check(red > 800 * 20)
        }
    }
}
