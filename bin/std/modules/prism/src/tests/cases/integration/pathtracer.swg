#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Renders `frames` frames of `scene` path traced into `display`, the camera looking at `camera`.
func renderTraced(gpu: IDevice, renderer: *Renderer, scene: *const Scene, camera: OrbitCamera, display: TargetHandle, frames: u32)->Pixel.Image
{
    expect renderer.upload(scene)
    var world: RenderWorld
    world.extract(scene)
    for frames
    {
        expect renderer.render(ref world, camera, display, {0, 0, 0, 1})
    }

    return expect gpu.readTarget(display)
}

// Returns the mean linear value of the red channel of `image`.
func meanRed(image: Pixel.Image)->f64
{
    var sum: f64 = 0
    for y in image.height
    {
        for x in image.width
        {
            sum += srgbValue(image.pixelColor(x, y).r)
        }
    }

    return sum / cast(f64, image.width * image.height)
}

// A white furnace: under a uniform environment, a white Lambertian sphere and a white mirror
// sphere reflect exactly the light around them, so the path traced image is uniform: they
// disappear, within the noise of 128 samples per pixel.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    var renderer = expect Renderer.create(gpu)
    renderer.settings.screenSpace.enabled = false
    expect renderer.setEnvironment(uniformEnvironment(1))
    with ref renderer.settings
    {
        .mode        = .PathTraced
        .background  = .Environment
        .toneMapper  = .Clamp
        .exposure    = {0.5}
        .pathTracing = {bounces: 4, samplesPerFrame: 16}
    }

    let display = expect gpu.createTarget({width: 24, height: 24})
    defer gpu.destroyTarget(display)

    var mirror = lambertian({1, 1, 1})
    mirror.metallic  = 1
    mirror.roughness = 0
    let materials: [2] Material = [lambertian({1, 1, 1}), mirror]
    for material in materials
    {
        var scene: Scene
        scene.materials.add(material)
        var sphere = primitiveOf(0)
        addSphere(ref sphere, 1, 24)
        var primitives: Array!{Primitive}
        primitives.add(#move sphere)
        placeMesh(ref scene, #move primitives)

        var camera: OrbitCamera
        camera.fit(scene.bounds())
        let image = renderTraced(gpu, ref renderer, ref scene, camera, display, 8)
        let mean = meanRed(image)
        Console.printf("white furnace: mean %, expected 0.5\n", mean)
        Swag.require(Math.abs(mean - 0.5) < 0.5 * 0.01)
        for y in image.height
        {
            for x in image.width
            {
                let shown = image.pixelColor(x, y)
                Swag.require(Math.abs(cast(s32, shown.r) - srgbCode(0.5)) <= 10 and shown.r == shown.g and shown.g == shown.b)
            }
        }
    }
}

// Inside a closed box whose walls all emit `Le` and reflect a share `albedo` of the light, the
// radiance everywhere is `Le / (1 - albedo)`: every bounce, by light sampling of the emissive
// triangles, by sampled directions reaching them, and by Russian roulette, adds its share.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    var renderer = expect Renderer.create(gpu)
    renderer.settings.screenSpace.enabled = false
    with ref renderer.settings
    {
        .mode        = .PathTraced
        .toneMapper  = .Clamp
        .pathTracing = {bounces: 48, samplesPerFrame: 32}
    }

    var scene: Scene
    scene.materials.add(lambertian({0.5, 0.5, 0.5}, {1, 1, 1}, 0.1))
    var box = primitiveOf(0)

    // Six inward faces of the cube from -1 to 1.
    addQuad(ref box, {-1, -1, -1}, {0, 0, 2}, {2, 0, 0})
    addQuad(ref box, {-1, 1, -1}, {2, 0, 0}, {0, 0, 2})
    addQuad(ref box, {-1, -1, -1}, {2, 0, 0}, {0, 2, 0})
    addQuad(ref box, {-1, -1, 1}, {0, 2, 0}, {2, 0, 0})
    addQuad(ref box, {-1, -1, -1}, {0, 2, 0}, {0, 0, 2})
    addQuad(ref box, {1, -1, -1}, {0, 0, 2}, {0, 2, 0})
    var primitives: Array!{Primitive}
    primitives.add(#move box)
    placeMesh(ref scene, #move primitives)

    let display = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(display)
    var camera: OrbitCamera
    camera.distance = 0.5
    camera.yaw      = Angle.fromDegrees(30)
    camera.pitch    = Angle.fromDegrees(20)

    let image = renderTraced(gpu, ref renderer, ref scene, camera, display, 8)
    let mean  = meanRed(image)
    Console.printf("interior furnace: mean %, expected 0.2\n", mean)
    Swag.require(Math.abs(mean - 0.2) < 0.2 * 0.03)
    for y in image.height
    {
        for x in image.width
        {
            Swag.require(Math.abs(cast(s32, image.pixelColor(x, y).r) - srgbCode(0.2)) <= 12)
        }
    }
}

// A Cornell box lit by a ceiling panel: the light bounces off the red and green walls onto the
// white floor and ceiling, which turn red near the red wall and green near the green one, and
// every frame adds its samples to the average.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    var renderer = expect Renderer.create(gpu)
    renderer.settings.screenSpace.enabled = false
    with ref renderer.settings
    {
        .mode        = .PathTraced
        .toneMapper  = .Clamp
        .pathTracing = {bounces: 6, samplesPerFrame: 32}
    }

    var scene: Scene
    scene.materials.add(lambertian({0.75, 0.75, 0.75}))
    scene.materials.add(lambertian({0.75, 0.1, 0.1}))
    scene.materials.add(lambertian({0.1, 0.75, 0.1}))
    scene.materials.add(lambertian({0, 0, 0}, {1, 1, 1}, 8))

    var white = primitiveOf(0)
    addQuad(ref white, {-1, -1, -1}, {0, 0, 2}, {2, 0, 0})       // Floor.
    addQuad(ref white, {-1, 1, -1}, {2, 0, 0}, {0, 0, 2})        // Ceiling.
    addQuad(ref white, {-1, -1, -1}, {2, 0, 0}, {0, 2, 0})       // Back wall.
    var red = primitiveOf(1)
    addQuad(ref red, {-1, -1, -1}, {0, 2, 0}, {0, 0, 2})         // Left wall.
    var green = primitiveOf(2)
    addQuad(ref green, {1, -1, -1}, {0, 0, 2}, {0, 2, 0})        // Right wall.
    var light = primitiveOf(3)
    addQuad(ref light, {-0.3, 0.99, -0.3}, {0.6, 0, 0}, {0, 0, 0.6})

    var primitives: Array!{Primitive}
    primitives.add(#move white)
    primitives.add(#move red)
    primitives.add(#move green)
    primitives.add(#move light)
    placeMesh(ref scene, #move primitives)

    let display = expect gpu.createTarget({width: 32, height: 32})
    defer gpu.destroyTarget(display)
    var camera: OrbitCamera
    camera.target   = {0, 0, 0}
    camera.distance = 3.4

    let image = renderTraced(gpu, ref renderer, ref scene, camera, display, 8)

    // Rows of the image count from the bottom: the floor, then the ceiling.
    for row in [3, 28]
    {
        let nearRed   = image.pixelColor(6, row)
        let nearGreen = image.pixelColor(25, row)
        Console.printf("cornell: row %, near red % % %, near green % % %\n", row, nearRed.r, nearRed.g, nearRed.b, nearGreen.r, nearGreen.g, nearGreen.b)
        Swag.require(nearRed.r > nearRed.g + 8 and nearGreen.g > nearGreen.r + 8)
    }

    Swag.require(renderer.pathTracer.samples == 8 * 32)
}
