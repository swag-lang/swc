#global #[Swag.StrictSafety]
#global private

using Core.Math, Gpu.Vulkan

// With a 90 degree field of view and 128 rows, a tile spans a quarter
// of the distance to a front-facing plane. Move through the overlap
// between two scales and back, keeping both histories in one buffer.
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

    var wall = primitiveOf(0)
    addQuad(ref wall, {-5, -5, 0}, {10, 0, 0}, {0, 10, 0})
    var mesh: Mesh
    mesh.primitives.add(#move wall)
    var scene: Scene
    scene.meshes.add(#move mesh)
    scene.materials.add(lambertian({0.7, 0.7, 0.7}))
    scene.nodes.add(Node{mesh: 0})
    scene.roots.add(0)
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(gpu, {quality: .High})
    renderer.settings.resolution.dynamic = false
    renderer.settings.solarSky.enabled   = false
    expect renderer.setEnvironment(giSky(), GiSkyOptions)
    expect renderer.upload(ref scene)
    let target = expect gpu.createTarget({width: 128, height: 128})
    defer gpu.destroyTarget(target)

    Swag.require(ScreenSpaceLighting.WorldGatherBytes == 5767168)
    var cache: BufferHandle
    var camera = OrbitCamera{sceneRadius: 8, verticalFov: Angle.fromDegrees(90)}
    for distance, step in [0.96_f32, 2.71529_f32, 3.84_f32, 0.24_f32, 0.96_f32]
    {
        camera.distance = distance
        for _ in 6
        {
            expect renderer.render(ref world, camera, target, {})
        }

        discard expect Prism.readTarget(gpu, target)
        let screen = ref renderer.viewState.screenSpace
        Swag.require(screen.worldGatherCache.isValid())
        Swag.require(not cache.isValid() or cache == screen.worldGatherCache)
        cache = screen.worldGatherCache

        // Empty and locked reserve tags 0 and 1. Level -10 starts at 2.
        // Inspect only fresh publications from the last two phases.
        let words = readFloats(gpu, cache, 0, ScreenSpaceLighting.WorldGatherBytes / 4)
        var levels: u32
        for i in ScreenSpaceLighting.WorldGatherCapacity
        {
            let base = i * 44
            let tag  = cast #bit (u32, words[base + 3])
            if not tag
            {
                continue
            }

            Swag.require(tag >= 2 and tag <= 24)
            let frame = cast #bit (u32, words[base + 11])
            if frame + 1 >= screen.probes.gather
            {
                levels |= 1_u32 << tag
            }
        }

        let expected: [5] u32 = [1 << 12, (1 << 12) | (1 << 13), 1 << 13, 1 << 11, 1 << 12]
        Swag.require(levels == expected[step])
    }
}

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
                const Atlas = #offsetof(Shading.GatherPush.history)
                let previous  = boundResource(lighting, lighting.gatherPipeline, Atlas)
                let current   = boundResource(lighting, lighting.gatherPipeline, Atlas + 4, .Storage)
                let sectors   = boundResource(lighting, lighting.gatherFilterPipeline, 12)
                let diffuse   = boundResource(lighting, lighting.gatherFilterPipeline, 16, .Storage)
                let proposals = boundResource(lighting, lighting.gatherPlacementPipeline, #offsetof(Shading.GatherPush.params), .Storage)
                let receivers = boundResource(lighting, lighting.gatherPipeline, #offsetof(Shading.GatherPush.params))
                let prior     = boundResource(lighting, lighting.gatherPlacementPipeline, Atlas)
                Swag.check(proposals.isValid() and proposals.id == receivers.id and proposals.id != current.id)
                Swag.check(prior.id == previous.id)
                Swag.check(current.isValid() and previous.id != current.id)
                Swag.check(sectors.id == current.id and diffuse.isValid() and diffuse.id != current.id)
                Swag.check(previous.isValid() == (frame != 0))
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
        Swag.check((livePasses(ref renderer, "screen probe spatial filter") > 0) == (mode == .Adaptive))
        Swag.check((livePasses(ref renderer, "probe visibility diagnostics") > 0) == diagnostic)

        if mode == .Adaptive
        {
            // The denoiser covers the entire odd-sized output for both
            // signal resolutions. Its ramp follows the world volume.
            let gather = screen.temporalPipelines[cast(u32, ScreenTemporalSignal.Gather)]

            // The extra rays after a pan must use the previous state
            // of this view, never the texture being written this frame.
            let rayState    = boundResource(screen, screen.gatherPipeline, #offsetof(Shading.GatherPush.params) + 12)
            let filterState = boundResource(screen, gather, #offsetof(Shading.TemporalPush.previousLength))
            Swag.check(rayState.isValid() and rayState.id == filterState.id)
            let spatial = boundResource(screen, screen.gatherFilterPipeline, 16, .Storage)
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
