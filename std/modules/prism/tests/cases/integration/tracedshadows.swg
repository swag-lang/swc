#global private

using Core, Core.Math

const SlabSize = 129_u32

// Returns the share of a sun disk of angular radius `radius` around the unit direction `toward`
// that the ground point at `x` sees past a slab over x < 0 whose top lies `top` above the ground:
// a ray toward the disk passes the slab when it is still at x >= 0 at the slab's top. The disk is
// integrated uniformly over its solid angle by the midpoint rule, as the traced rays sample it.
func slabVisibility(x, top: f32, toward: Vector3, radius: f32)->f32
{
    const Steps = 256_u32
    let cosRadius = Math.cos(radius)
    let up        = Math.abs(toward.z) < 0.999 ? Vector3{0, 0, 1} : Vector3{1, 0, 0}
    let tangent   = up.cross(toward).normalized()
    let bitangent = toward.cross(tangent)
    var seen      = 0_u32
    for i in Steps
    {
        let cosine = 1 - (cast(f32, i) + 0.5) / cast(f32, Steps) * (1 - cosRadius)
        let sine   = Math.sqrt(1 - cosine * cosine)
        for j in Steps
        {
            let phi = 2 * Math.ConstF32.Pi * (cast(f32, j) + 0.5) / cast(f32, Steps)
            let l   = tangent * (sine * Math.cos(phi)) + bitangent * (sine * Math.sin(phi)) + toward * cosine
            if x + l.x * top / l.y >= 0
            {
                seen += 1
            }
        }
    }

    return cast(f32, seen) / cast(f32, Steps * Steps)
}

// Returns the linear red of `image`, decoded from sRGB, at the pixel where `viewProjection` sees
// the ground point `point`, and the ground point the center of that pixel shows.
func groundSample(image: Pixel.Image, viewProjection: Matrix4x4, point: Vector3)->struct {red: f32, ground: Vector3}
{
    let size = cast(f32, image.width)
    let ndc  = viewProjection.transformPoint(point)
    let x    = cast(s32, (ndc.x + 1) * 0.5 * size)
    let y    = cast(s32, (1 - ndc.y) * 0.5 * size)
    let code = cast(f32, image.pixelColor(x, y).r) / 255
    let red  = code <= 0.04045 ? code / 12.92 : Math.pow((code + 0.055) / 1.055, 2.4)

    // The ray through the pixel center meets the ground plane.
    let inverse = viewProjection.inverted()
    let centerX = (cast(f32, x) + 0.5) / size * 2 - 1
    let centerY = 1 - (cast(f32, y) + 0.5) / size * 2
    let near    = inverse.transformPoint({centerX, centerY, 0})
    let far     = inverse.transformPoint({centerX, centerY, 1})
    let along   = near.y / (near.y - far.y)
    return {red, near + (far - near) * along}
}

func shadowReadsHistory(renderer: *const Prism.Renderer)->bool
{
    let screen = ref renderer.screenSpace
    let filter = screen.temporalPipelines[cast(u32, ScreenTemporalSignal.Occlusion)]
    for ref dispatch in screen.dispatches where dispatch.pipeline.id == filter.id
    {
        let flags = cast(ScreenTemporalFlags, dispatch.constants[#offsetof(Shading.TemporalPush.flags) / 4])
        return (flags & ScreenTemporalFlags.HistoryValid) != 0
    }

    Swag.require(false, "the frame did not denoise the traced shadow")
    return false
}

// Renders `scene` from `camera` with linear output, no environment and no contact shadows, in
// frames that trace the scene for the reflections, and returns the last of 48 frames: with
// `shadowed`, the sun's shadow is traced, four rays per pixel and frame, in place of a shadow map
// too coarse to draw it; without, nothing casts it.
func renderSlab(gpu: Prism.IDevice, scene: *const Prism.Scene, camera: Prism.OrbitCamera, shadowed: bool)->Pixel.Image fail
{
    var renderer = try Prism.Renderer.create(gpu, {quality: .Reference})
    renderer.settings.toneMapper                      = .Clamp
    renderer.settings.environmentIntensity            = 0
    renderer.settings.solarSky.enabled                = false
    renderer.settings.contactShadows.enabled          = false
    renderer.settings.screenSpace.enabled             = true
    renderer.settings.screenSpace.occlusion.enabled   = false
    renderer.settings.screenSpace.reflections.enabled = false
    renderer.settings.screenSpace.diffuse.enabled     = false
    renderer.settings.tracedReflections.enabled       = true
    renderer.settings.shadows.enabled                 = shadowed
    renderer.settings.shadows.traced                  = {enabled: true, rays: 4}

    // One cascade of 32 texels, each wider than the penumbra: the rays must replace it.
    renderer.settings.shadows.atlasSize    = 256
    renderer.settings.shadows.cascadeCount = 1
    renderer.settings.shadows.cascadeSize  = 32
    try renderer.upload(scene)
    var world: Prism.RenderWorld
    world.extract(scene)

    let target = try gpu.createTarget({width: SlabSize, height: SlabSize})
    defer gpu.destroyTarget(target)
    for _ in 48
    {
        try renderer.render(ref world, camera, target, {0, 0, 0, 1})
    }

    let image = try Prism.readTarget(gpu, target)
    if shadowed
    {
        Swag.require(shadowReadsHistory(ref renderer))

        // No ray from the ground can hit the slab once the reach is shortened.
        renderer.settings.shadows.traced.distance = 0.25
        try renderer.render(ref world, camera, target, {0, 0, 0, 1})
        Swag.require(not shadowReadsHistory(ref renderer))
        let open  = try Prism.readTarget(gpu, target)
        let viewProjection = camera.viewMatrix().multiplied(camera.projectionMatrix(1))
        let umbra = Vector3{camera.target.x - 0.3, 0, 0}
        Swag.require(groundSample(open, viewProjection, umbra).red > groundSample(image, viewProjection, umbra).red + 0.1)

        renderer.settings.shadows.traced.distance = 0
        for _ in 2
        {
            try renderer.render(ref world, camera, target, {0, 0, 0, 1})
        }

        Swag.require(shadowReadsHistory(ref renderer))
        let lightNode = scene.roots.back()
        var sun       = scene.lights[scene.nodes[lightNode].light]
        sun.angularDiameter = Angle.fromDegrees(0)
        world.setLight(world.lightOf(lightNode), sun)
        try renderer.render(ref world, camera, target, {0, 0, 0, 1})
        Swag.require(not shadowReadsHistory(ref renderer))
        try renderer.render(ref world, camera, target, {0, 0, 0, 1})
        Swag.require(shadowReadsHistory(ref renderer))
    }

    return image
}

// A slab one meter above the ground covers x < 0, under a sun of 12 degrees at 45 degrees
// elevation that travels toward +X. Across the edge of its shadow, the share of the sun the ground
// receives follows the share of the disk a ray toward it sees past the slab, integrated over the
// disk: dark in the umbra, lit beyond the penumbra, and partly lit within it. The ratio of the
// ground's light to the same ground without a shadow measures it, at the ground point of each
// pixel center, averaged along the edge.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Height    = 1_f32
    const Thickness = 0.02_f32

    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not TracedReflections.supports(gpu.features()) or not RayScene.isSupported(gpu)
    {
        reportSkippedCase()
        return
    }

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{baseColor: {1, 1, 1, 1}, metallic: 0, roughness: 1})
    addBoxNode(ref scene, {-6, -0.2, -6}, {6, 0, 6})
    addBoxNode(ref scene, {-6, Height, -6}, {0, Height + Thickness, 6})
    scene.lights.add(Prism.Light{kind: .Directional, intensity: 2, angularDiameter: Angle.fromDegrees(12)})
    var sun = Prism.Node{light: 0, hasMatrix: true}
    sun.matrix = Matrix4x4.createLookAt({0, 0, 0}, {1, -1, 0}, {0, 1, 0}).inverted()
    scene.nodes.add(#move sun)
    scene.roots.add(cast(u32, scene.nodes.count - 1))

    var camera: Prism.OrbitCamera
    camera.target      = {Height + Thickness, 0, 0}
    camera.distance    = 5
    camera.pitch       = Angle.fromDegrees(89)
    camera.sceneRadius = 12

    let shadowed       = expect renderSlab(gpu, scene, camera, true)
    let open           = expect renderSlab(gpu, scene, camera, false)
    let viewProjection = camera.viewMatrix().multiplied(camera.projectionMatrix(1))
    let toward         = Vector3{-1, 1, 0}.normalized()
    let radius         = Angle.fromDegrees(6).radians
    let top            = Height + Thickness

    // From the umbra, through the penumbra, to the open ground.
    let offsets: [5] f32 = [-0.3, -0.1, 0, 0.1, 0.3]
    for offset in offsets
    {
        var measured, expected = 0_f32
        for k in 9
        {
            let sample = groundSample(shadowed, viewProjection, {top + offset, 0, (cast(f32, k) - 4) * 0.05})
            let lit    = groundSample(open, viewProjection, {top + offset, 0, (cast(f32, k) - 4) * 0.05})
            measured += sample.red / Math.max(lit.red, 1e-4)
            expected += slabVisibility(sample.ground.x, top, toward, radius)
        }

        measured /= 9
        expected /= 9
        Console.printf("traced shadow at x = %: % (expected %)\n", top + offset, measured, expected)
        Swag.require(Math.abs(measured - expected) < 0.05, "the traced shadow differs from the share of the sun's disk the ground sees")
    }
}

// Keep the mapped shadow while the only pass supplying the traced scene is pending.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    if not RayScene.isSupported(gpu) or not Swag.workerCount()
    {
        reportSkippedCase()
        return
    }

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{baseColor: {1, 1, 1, 1}, metallic: 0, roughness: 1})
    addBoxNode(ref scene, {-6, -0.2, -6}, {6, 0, 6})
    addBoxNode(ref scene, {-2, 0, -2}, {0, 1, 2})
    scene.lights.add(Prism.Light{kind: .Directional, intensity: 2})
    scene.nodes.add(Prism.Node{light: 0, hasMatrix: true, matrix: Matrix4x4.createLookAt({0, 0, 0}, {1, -1, 0}, {0, 1, 0}).inverted()})
    scene.roots.add(cast(u32, scene.nodes.count - 1))

    var executor: Swag.Executor
    executor.start()
    defer executor.close()
    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference, deferMaterialPipelines: true})
    renderer.settings.environmentIntensity            = 0
    renderer.settings.solarSky.enabled                = false
    renderer.settings.contactShadows.enabled          = false
    renderer.settings.screenSpace.enabled             = true
    renderer.settings.screenSpace.occlusion.enabled   = false
    renderer.settings.screenSpace.reflections.enabled = false
    renderer.settings.screenSpace.diffuse.enabled     = false
    renderer.settings.emissiveLights                  = false
    renderer.settings.tracedReflections.enabled       = false
    renderer.settings.volumetricFog.enabled           = false
    renderer.settings.shadows.enabled                 = true
    renderer.settings.shadows.virtual.enabled         = false
    renderer.settings.shadows.traced.enabled          = false
    renderer.settings.shadows.atlasSize               = 128
    renderer.settings.shadows.cascadeSize             = 64
    renderer.settings.shadows.cascadeCount            = 1
    renderer.settings.globalIllumination.enabled      = true
    renderer.probeRayQueries                          = false
    expect renderer.upload(scene)

    var world: Prism.RenderWorld
    world.extract(scene)
    var camera: Prism.OrbitCamera
    camera.fit(scene.bounds())
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    let clear = Vector4{0, 0, 0, 1}

    renderer.settings.globalIllumination.enabled = false
    for _ in 3
    {
        expect renderer.render(ref world, camera, target, clear)
        device.waitForShaderCooks()
        device.publishCompletedPipelines()
    }

    Swag.require(livePasses(ref renderer, "shadow") != 0)
    let rayQueries = renderer.probeRayQueries and renderer.rayStructures.isBuilt()
    let probeName = GlobalIllumination.prepareTracePipeline(device, ref renderer.rayScene, rayQueries)
    device.waitForShaderCooks()
    let pending = Gpu.Diagnostics.findBuiltCompute(device, probeName)

    renderer.settings.shadows.traced.enabled     = true
    renderer.settings.globalIllumination.enabled = true
    scope
    {
        Gpu.Diagnostics.setComputeBuilt(device, pending, false)
        defer Gpu.Diagnostics.setComputeBuilt(device, pending, true)
        expect renderer.render(ref world, camera, target, clear)
        Swag.require(not renderer.viewPreparation.traces)
        Swag.require(livePasses(ref renderer, "shadow") != 0)
        Swag.require(livePasses(ref renderer, "traced shadow") == 0)
    }

    // Queue the shadow without letting a fast worker publish it in this call.
    let lanes = device.pipelineConcurrency()
    device.setPipelineConcurrency(0)
    Swag.require(not (expect renderer.screenSpace.prepareTracedShadow(gpu, renderer.rayScene.traceMaterials, device)))
    device.setPipelineConcurrency(lanes)
    device.waitForShaderCooks()
    let shadow = Gpu.Diagnostics.findBuiltCompute(device, "tracedshadow.comp")

    let filter = shadow
    scope
    {
        Gpu.Diagnostics.setComputeBuilt(device, filter, false)
        defer Gpu.Diagnostics.setComputeBuilt(device, filter, true)
        let before = device.stats()
        renderer.deviceThread = ref executor
        let prepare   = func||(_: Threading.TaskJob) fail {}
        let completed = func||(failure: maybe any) { Swag.require(not failure) }
        let request   = Prism.RenderView{camera: camera, target: target, settings: renderer.settings, background: clear}
        expect renderer.renderPrepared(ref world, prepare, request, completed)
        expect renderer.renderPrepared(ref world, prepare, request, completed)
        renderer.finishFrames()
        Swag.require(renderer.viewPreparation.traces)
        Swag.require(livePasses(ref renderer, "shadow") != 0)
        Swag.require(livePasses(ref renderer, "traced shadow") == 0)
        let after = device.stats()
        Swag.require(after.blockingCompiles == before.blockingCompiles and after.awaitedPipelines == before.awaitedPipelines)
    }

    expect renderer.render(ref world, camera, target, clear)
    Swag.require(livePasses(ref renderer, "shadow") == 0)
    Swag.require(livePasses(ref renderer, "traced shadow") == 1)
}

// Editing the bias redraws the existing casters with their compiled pipelines.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference, deferMaterialPipelines: true})
    renderer.settings.samples                 = 1
    renderer.settings.environmentIntensity    = 0
    renderer.settings.solarSky.enabled        = false
    renderer.settings.screenSpace.enabled     = false
    renderer.settings.shadows.enabled         = true
    renderer.settings.shadows.virtual.enabled = false
    renderer.settings.shadows.atlasSize       = 256
    renderer.settings.shadows.cascadeSize     = 128
    renderer.settings.shadows.cascadeCount    = 1

    var scene: Prism.Scene
    scene.materials.add(Prism.Material{baseColor: {1, 1, 1, 1}, metallic: 0, roughness: 1})
    addBoxNode(ref scene, {-6, -0.2, -6}, {6, 0, 6})
    addBoxNode(ref scene, {-2, 0, -2}, {0, 1, 2})
    scene.lights.add(Prism.Light{kind: .Directional, intensity: 2})
    scene.nodes.add(Prism.Node{light: 0, hasMatrix: true, matrix: Matrix4x4.createLookAt({0, 0, 0}, {1, -1, 0}, {0, 1, 0}).inverted()})
    scene.roots.add(cast(u32, scene.nodes.count - 1))
    expect renderer.upload(scene)
    var world: Prism.RenderWorld
    world.extract(scene)
    var camera: Prism.OrbitCamera
    camera.target      = {1, 0, 0}
    camera.distance    = 5
    camera.pitch       = Angle.fromDegrees(89)
    camera.sceneRadius = 12

    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    let defaults = renderer.settings.shadows
    for _ in 3
    {
        expect renderer.render(ref world, camera, target, {})
        device.waitForShaderCooks()
        device.publishCompletedPipelines()
    }

    var slot = PipelineCache.Missing
    for i in cast(u32, renderer.pipelines.count()) where renderer.pipelines.key(i).pass() == .Shadow
    {
        slot = i
        break
    }

    Swag.require(slot != PipelineCache.Missing)
    let pipeline = renderer.pipelines.handle(slot)
    let baseline = expect Prism.readTarget(gpu, target)
    Swag.require(baseline.pixelColor(32, 32).r > 60)
    let before = device.stats()

    // A very negative bias brings the caster depths forward, shadowing the lit floor.
    renderer.settings.shadows.depthBias = -1e8
    renderer.settings.shadows.slopeBias = 0
    expect renderer.render(ref world, camera, target, {})
    Swag.require(renderer.pipelines.handle(slot).id == pipeline.id)
    let biased = expect Prism.readTarget(gpu, target)
    Swag.require(biased.pixelColor(32, 32).r < baseline.pixelColor(32, 32).r / 2)

    renderer.settings.shadows = defaults
    expect renderer.render(ref world, camera, target, {})
    Swag.require(renderer.pipelines.handle(slot).id == pipeline.id)
    let restored = expect Prism.readTarget(gpu, target)
    Swag.require(restored.pixels.toSlice() == baseline.pixels.toSlice())
    let after = device.stats()
    Swag.require(after.blockingCompiles == before.blockingCompiles and after.awaitedPipelines == before.awaitedPipelines)

    // The bias travels with each view, including when both views redraw in one batch.
    let other = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(other)
    var biasedSettings = renderer.settings
    biasedSettings.shadows.depthBias = -1e8
    biasedSettings.shadows.slopeBias = 0
    var views: [2] Prism.RenderView = [
        {view: renderer.createView(), camera: camera, target: target, settings: renderer.settings},
        {view: renderer.createView(), camera: camera, target: other,  settings: biasedSettings}]
    for _ in 3
    {
        expect renderer.renderViews(ref world, views)
        device.waitForShaderCooks()
        device.publishCompletedPipelines()
    }

    Swag.require((expect Prism.readTarget(gpu, target)).pixels.toSlice() == baseline.pixels.toSlice())
    Swag.require((expect Prism.readTarget(gpu, other)).pixels.toSlice() == biased.pixels.toSlice())
    swap(ref views[0].settings.shadows, ref views[1].settings.shadows)
    expect renderer.renderViews(ref world, views)
    Swag.require((expect Prism.readTarget(gpu, target)).pixels.toSlice() == biased.pixels.toSlice())
    Swag.require((expect Prism.readTarget(gpu, other)).pixels.toSlice() == baseline.pixels.toSlice())
}
