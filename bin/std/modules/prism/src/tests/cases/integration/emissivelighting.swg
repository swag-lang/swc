#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Builds a white floor under an emissive panel facing down, in a world without other light.
func panelScene(radiance: f32)->Scene
{
    var result: #returntype
    result.materials.add(lambertian({0.75, 0.75, 0.75}))
    result.materials.add(lambertian({0, 0, 0}, {1, 1, 1}, radiance))

    var floor = primitiveOf(0)
    addQuad(ref floor, {-3, 0, -3}, {0, 0, 6}, {6, 0, 0})
    var panel = primitiveOf(1)
    addQuad(ref panel, {-0.5, 1, -0.5}, {1, 0, 0}, {0, 0, 1})

    var primitives: Array!{Primitive}
    primitives.add(#move floor)
    primitives.add(#move panel)
    placeMesh(ref result, #move primitives)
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

// The floor lit by the panel through the reservoirs of the raster frame matches the path traced
// direct light of the same scene: block by block within 8 percent of the panel's brightest
// reflection, once the reservoirs have reused a few frames.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    let display = expect gpu.createTarget({width: 32, height: 32})
    defer gpu.destroyTarget(display)
    var camera: OrbitCamera
    camera.target   = {0, 0, 0}
    camera.distance = 4
    camera.pitch    = Angle.fromDegrees(60)

    var scene = panelScene(4)
    var world: RenderWorld
    world.extract(ref scene)

    // Reference: one bounce of path tracing, which is the direct light alone.
    var reference: Array!{f64}
    scope
    {
        var renderer = expect Renderer.create(gpu)
        renderer.settings.screenSpace.enabled = false
        with ref renderer.settings
        {
            .mode                 = .PathTraced
            .toneMapper           = .Clamp
            .environmentIntensity = 0
            .pathTracing          = {bounces: 1, samplesPerFrame: 64}
        }

        expect renderer.upload(ref scene)
        for 4
        {
            expect renderer.render(ref world, camera, display, {0, 0, 0, 1})
        }

        reference = blockMeans(expect gpu.readTarget(display), 4)
    }

    // Raster frames lit by the reservoirs, averaged over frames once the history has filled.
    var renderer = expect Renderer.create(gpu)
    renderer.settings.screenSpace.enabled = false
    with ref renderer.settings
    {
        .samples              = 1
        .toneMapper           = .Clamp
        .environmentIntensity = 0
        .emissiveLights       = true
    }

    expect renderer.upload(ref scene)
    var sum: Array!{f64}
    sum.resize(reference.count)
    let frames = 8
    for frame in 4 + frames
    {
        expect renderer.render(ref world, camera, display, {0, 0, 0, 1})
        if frame >= 4
        {
            let means = blockMeans(expect gpu.readTarget(display), 4)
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
    var meanReference, meanRaster: f64
    for i in sum.count
    {
        worst = Math.max(worst, Math.abs(sum[i] - reference[i]))
        meanReference += reference[i]
        meanRaster += sum[i]
    }

    Console.printf("emissive: brightest %, worst block difference %, means % and %\n", brightest, worst, meanReference / sum.count, meanRaster / sum.count)
    Swag.require(brightest > 0.2)
    Swag.require(worst < 0.08 * brightest)
    Swag.require(Math.abs(meanRaster - meanReference) < 0.03 * meanReference)
}

// Without emissive triangles, or with the setting off, the frame runs no emissive pass.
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

    var scene = panelScene(4)
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(gpu)
    renderer.settings.screenSpace.enabled = false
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
