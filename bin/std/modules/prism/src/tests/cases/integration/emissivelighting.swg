#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

const PanelRadiance = 4_f32
const FloorAlbedo   = 0.75_f32

// Builds a white floor under an emissive panel facing down, in a world without other light.
func panelScene()->Scene
{
    var result: #returntype
    result.materials.add(lambertian({FloorAlbedo, FloorAlbedo, FloorAlbedo}))
    result.materials.add(lambertian({0, 0, 0}, {1, 1, 1}, PanelRadiance))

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

// Integrates the panel's irradiance over its unit square and applies the floor's Lambertian
// response. With parallel surfaces a meter apart, each cosine is the inverse distance.
func panelReference(camera: OrbitCamera, size, block: s32)->Array!{f64}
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
                    let hit  = eye - ray * (eye.y / ray.y)
                    for row in Samples
                    {
                        let dz = (cast(f32, row) + 0.5) / Samples - 0.5 - hit.z
                        for column in Samples
                        {
                            let dx = (cast(f32, column) + 0.5) / Samples - 0.5 - hit.x
                            let distanceSquared = 1 + dx * dx + dz * dz
                            sum += 1.0 / cast(f64, distanceSquared * distanceSquared)
                        }
                    }
                }
            }

            result.add(sum * (FloorAlbedo * PanelRadiance / Math.ConstF64.Pi) / cast(f64, Samples * Samples * block * block))
        }
    }

    return result
}

// The lit floor agrees with the direct light integral, block by block, once the reservoirs
// have reused a few frames.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    const Size  = 32
    const Block = 4
    let display = expect gpu.createTarget({width: Size, height: Size})
    defer gpu.destroyTarget(display)
    var camera: OrbitCamera
    camera.target      = {0.5, 0, 0}
    camera.distance    = 1
    camera.pitch       = Angle.fromDegrees(60)
    camera.verticalFov = Angle.fromDegrees(60)

    var scene = panelScene()
    var world: RenderWorld
    world.extract(ref scene)

    let reference = panelReference(camera, Size, Block)
    var renderer  = expect Renderer.create(gpu)
    renderer.settings.screenSpace.enabled = false
    with ref renderer.settings
    {
        .solarSky.enabled     = false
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
            let means = blockMeans(expect gpu.readTarget(display), Block)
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
    Swag.require(worst < 0.08 * brightest)
    Swag.require(Math.abs(meanRendered - meanReference) < 0.03 * meanReference)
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

    var scene = panelScene()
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
