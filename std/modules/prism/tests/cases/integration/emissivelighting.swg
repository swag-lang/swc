#global private

using Core, Core.Math

const FloorAlbedo = 0.75_f32

// A unit square facing down, `height` above the point `center` of a floor.
struct Panel
{
    center:   Vector3
    height:   f32 = 1
    radiance: f32 = 4
}

// Builds a white floor under an emissive panel, in a world without other light.
func panelScene(panel: Panel)->Scene
{
    var result: #returntype
    result.materials.add(lambertian({FloorAlbedo, FloorAlbedo, FloorAlbedo}))
    result.materials.add(lambertian({0, 0, 0}, {1, 1, 1}, panel.radiance))

    var floor = primitiveOf(0)
    addQuad(ref floor, {-3, 0, -3}, {0, 0, 6}, {6, 0, 0})
    var light = primitiveOf(1)
    addQuad(ref light, {-0.5, panel.height, -0.5}, {1, 0, 0}, {0, 0, 1})

    var primitives: Array!{Primitive}
    primitives.add(#move floor)
    primitives.add(#move light)
    placeMesh(ref result, #move primitives)
    result.nodes[0].translation = panel.center
    return result
}

// Returns the mean linear red of each `block` by `block` square of `image`, row by row.
func blockMeans(image: Pixel.Image, block: s32)->Array!{f64}
{
    var result: #returntype
    for by in image.height / block
    {
        for bx in image.width / block
        {
            var sum: f64 = 0
            for y in by * block until (by + 1) * block
            {
                for x in bx * block until (bx + 1) * block
                {
                    sum += srgbValue(image.pixelColor(x, y).r)
                }
            }

            result.add(sum / cast(f64, block * block))
        }
    }

    return result
}

// Integrates the panel's irradiance over its unit square and applies the floor's Lambertian
// response. With parallel surfaces, each cosine is the height over the distance.
func panelReference(panel: Panel, camera: OrbitCamera, size, block: s32)->Array!{f64}
{
    const Samples = 12
    let inverse    = camera.viewMatrix().multiplied(camera.projectionMatrix(1)).inverted()
    let eye        = camera.position()
    let pixelScale = 2.0_f32 / cast(f32, size)
    var result: #returntype
    for by in size / block
    {
        for bx in size / block
        {
            var sum: f64
            for y in by * block until (by + 1) * block
            {
                for x in bx * block until (bx + 1) * block
                {
                    let ndcX = (cast(f32, x) + 0.5) * pixelScale - 1
                    let ndcY = 1 - (cast(f32, y) + 0.5) * pixelScale
                    let ray  = inverse.transformPoint({ndcX, ndcY, -1}) - eye
                    let hit  = eye - ray * (eye.y / ray.y) - panel.center
                    for row in Samples
                    {
                        let dz = (cast(f32, row) + 0.5) / Samples - 0.5 - hit.z
                        for column in Samples
                        {
                            let dx = (cast(f32, column) + 0.5) / Samples - 0.5 - hit.x
                            let distanceSquared = panel.height * panel.height + dx * dx + dz * dz
                            sum += 1.0 / cast(f64, distanceSquared * distanceSquared)
                        }
                    }
                }
            }

            let response = FloorAlbedo * panel.radiance * panel.height * panel.height / Math.ConstF64.Pi
            result.add(sum * response / cast(f64, Samples * Samples * block * block))
        }
    }

    return result
}

// Requires that the floor `camera` sees agrees with the direct light integral of `panel`, block by
// block, once the reservoirs have reused a few frames. With `mirror`, the image shows the floor in
// an upright mirror instead, at that place along X and of normal -X, in front of which `camera`
// has its own reflection: the view then sees the floor flipped, as the panel is, around Z = 0.
func requirePanelLight(panel: Panel, camera: OrbitCamera, mirror: f32 = 0, blockError: f64 = 0.08, meanError: f64 = 0.03)
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    const Size  = 32
    const Block = 4
    let display = expect gpu.createTarget({width: Size, height: Size})
    defer gpu.destroyTarget(display)
    var scene = panelScene(panel)
    var eye   = camera
    if mirror
    {
        scene.materials.add(Material{baseColor: {1, 1, 1, 1}, metallic: 1, roughness: 0})
        var glass = primitiveOf(2)
        addQuad(ref glass, {mirror, 0, -3}, {0, 0, 6}, {0, 3, 0})
        var primitives: Array!{Primitive}
        primitives.add(#move glass)
        placeMesh(ref scene, #move primitives)
        eye.target.x    = 2 * mirror - camera.target.x
        eye.yaw         = -camera.yaw
        eye.sceneRadius = camera.distance     // Keeps the mirror behind the near plane.
        Swag.require(camera.position().x > mirror and eye.position().x < mirror, "the mirror stands between the view and its reflection")
    }

    var world: RenderWorld
    world.extract(ref scene)

    let reference = panelReference(panel, camera, Size, Block)
    var renderer  = expect Renderer.create(gpu, {quality: .Reference})
    with ref renderer.settings
    {
        .solarSky.enabled     = false
        .samples              = 1
        .toneMapper           = .Clamp
        .environmentIntensity = 0
        .emissiveLights       = true
    }

    // The screen does not show the floor, so only rays can reflect it. The probes hold its further
    // bounces, which the reference leaves out.
    if mirror
    {
        renderer.settings.screenSpace.enabled          = true
        renderer.settings.tracedReflections.enabled    = true
        renderer.settings.globalIllumination.enabled   = true
        renderer.settings.globalIllumination.intensity = 0
    }

    expect renderer.upload(ref scene)
    var sum: Array!{f64}
    sum.resize(reference.count)
    let frames = 8
    for frame in 4 + frames
    {
        expect renderer.render(ref world, eye, display, {0, 0, 0, 1})
        if frame >= 4
        {
            let means = blockMeans(expect Prism.readTarget(gpu, display), Block)
            for i in sum.count
            {
                sum[i] += means[i] / frames
            }
        }
    }

    var brightest: f64 = 0
    for value in reference
    {
        brightest = Math.max(brightest, value)
    }

    var worst: f64 = 0
    var meanReference, meanRendered: f64
    for i in sum.count
    {
        worst         = Math.max(worst, Math.abs(sum[i] - reference[i]))
        meanReference += reference[i]
        meanRendered  += sum[i]
    }

    Console.printf("emissive: brightest %, worst block difference %, means % and %\n", brightest, worst, meanReference / sum.count, meanRendered / sum.count)
    Swag.require(brightest > 0.2)
    Swag.require(worst < blockError * brightest)
    Swag.require(Math.abs(meanRendered - meanReference) < meanError * meanReference)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var camera: OrbitCamera
    camera.target      = {0.5, 0, 0}
    camera.distance    = 1
    camera.pitch       = Angle.fromDegrees(60)
    camera.verticalFov = Angle.fromDegrees(60)
    requirePanelLight({}, camera)
}

// Shadow rays leave a surface with an offset that grows with the distance to the world origin.
// Far from it, the rays toward a panel close to the floor must still stop before the panel.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var camera: OrbitCamera
    camera.target      = {31.2, 0, 0}
    camera.distance    = 0.5
    camera.pitch       = Angle.fromDegrees(60)
    camera.verticalFov = Angle.fromDegrees(60)
    requirePanelLight({center: {30, 0, 0}, height: 0.1, radiance: 60}, camera)
}

// A floor seen in a mirror shows the light of the panel too: the emissive pass lights only the
// surfaces of the image, so the reflected hit has to sample the panel itself.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var camera: OrbitCamera
    camera.target      = {1, 0, 0}
    camera.distance    = 4.5
    camera.yaw         = Angle.fromDegrees(90)
    camera.pitch       = Angle.fromDegrees(26)
    camera.verticalFov = Angle.fromDegrees(12)
    requirePanelLight({}, camera, mirror: 3)
}

// The emissive pass starts when the scene is uploaded with emissive lighting enabled.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    let display = expect gpu.createTarget({width: 8, height: 8})
    defer gpu.destroyTarget(display)
    var camera: OrbitCamera
    camera.distance = 4

    var scene = panelScene({})
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    renderer.settings.samples = 1
    expect renderer.upload(ref scene)
    expect renderer.render(ref world, camera, display, {0, 0, 0, 1})
    Swag.require(not renderer.emissiveLighting.isCreated())

    renderer.settings.emissiveLights = true
    expect renderer.upload(ref scene)
    expect renderer.render(ref world, camera, display, {0, 0, 0, 1})
    Swag.require(renderer.emissiveLighting.isCreated())
    Swag.require(renderer.emissiveLighting.frame == 1)
}

// A live view keeps both history banks while another view grows. The renderer lights the
// resized view at the reduced grid and still uses the previous bank with its original extent.
#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    const MiB        = 1024_u64 * 1024
    const Budget     = 56 * MiB
    const GrowthRoom = 16 * MiB
    let device = openTestDevice({validation: true, shaderFallbacks: false, memoryBudget: Budget})
    defer closeTestDevice(device)
    let gpu: IDevice = device

    let other = expect gpu.createTarget({width: 384, height: 288})
    defer gpu.destroyTarget(other)
    let small = expect gpu.createTarget({width: 64, height: 48})
    defer gpu.destroyTarget(small)
    let large = expect gpu.createTarget({width: 512, height: 384})
    defer gpu.destroyTarget(large)

    var camera: OrbitCamera
    camera.target      = {0.5, 0, 0}
    camera.distance    = 1
    camera.pitch       = Angle.fromDegrees(60)
    camera.verticalFov = Angle.fromDegrees(60)
    var scene = panelScene({})
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    with ref renderer.settings
    {
        .solarSky.enabled      = false
        .samples               = 1
        .toneMapper            = .Clamp
        .environmentIntensity  = 0
        .emissiveLights        = true
    }

    expect renderer.upload(ref scene)
    var views = [RenderView{view: renderer.createView(), target: other, camera: camera, settings: renderer.settings},
                 RenderView{view: renderer.createView(), target: small, camera: camera, settings: renderer.settings}]
    defer renderer.destroyView(views[1].view)
    defer renderer.destroyView(views[0].view)
    var submissions: [2] ViewSubmission
    for _ in 2
    {
        expect renderer.renderViews(ref world, views, submissions)
        for submission in submissions
        {
            expect submission.waitForUses(gpu)
        }
    }

    // Fix the free budget after waiting for the old frames, independently of allocator
    // block reuse during warm-up.
    let available = device.availableMemory()
    Swag.require(available > GrowthRoom + 2 * MiB)
    let held = expect gpu.createBuffer({size: available - GrowthRoom, usage: .Storage}, [])
    defer gpu.destroyBuffer(held)

    let first  = ref renderer.stateOf(views[0].view)!.emissiveLighting
    let second = ref renderer.stateOf(views[1].view)!.emissiveLighting
    let retained = first.buffers()
    let lastSize = second.history[second.current].size
    let previous = second.history[second.current].surfaces.buffer
    let before   = device.stats()
    Console.printf("emissive budgets: % allocated, % available, first % × %, second % × %\n",
                   before.allocatedBytes, device.availableMemory(),
                   first.history[first.current].size[0], first.history[first.current].size[1], lastSize[0], lastSize[1])
    Swag.require(lastSize == [64, 48])

    views[1].target = large
    expect renderer.renderViews(ref world, views[1 to 1])
    let size = second.history[second.current].size
    Console.printf("emissive resized: % × %, % bytes allocated\n", size[0], size[1], device.stats().allocatedBytes)
    Swag.require(size[0] > 64 and size[0] < 512 and size[1] > 48 and size[1] < 384)
    Swag.require(second.history[1 - second.current].surfaces.buffer == previous)
    let reprojection = second.passes[0].constants.previousSize
    Swag.require(reprojection[0] == lastSize[0] and reprojection[1] == lastSize[1])
    Swag.require(first.buffers() == retained)
    Swag.require(second.frame >= 2)

    let image = expect Prism.readTarget(gpu, large)
    let center = srgbValue(image.pixelColor(256, 192).r)
    Console.printf("emissive resized center: %\n", center)
    Swag.require(center > 0.1)
    let after = device.stats()
    Swag.require(after.peakAllocatedBytes <= Budget)
    Swag.require(after.stateMismatches == 0 and after.validationMessages == 0)
}
