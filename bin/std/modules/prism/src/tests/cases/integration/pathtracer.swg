#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Returns a Lambertian material of albedo `albedo`, with no specular layer, emitting `emission`.
func lambertian(albedo: Vector3, emission: Vector3 = {}, strength: f32 = 1)->Material
{
    var result: #returntype
    result.baseColor        = {albedo.x, albedo.y, albedo.z, 1}
    result.metallic         = 0
    result.roughness        = 1
    result.specular.factor  = 0
    result.emissive         = emission
    result.emissiveStrength = strength
    return result
}

// Adds to `primitive` the quad of corner `origin` and edges `u` and `v`, facing `u` cross `v`.
func addQuad(primitive: *Primitive, origin, u, v: Vector3)
{
    let first  = cast(u32, primitive.positions.count)
    let normal = u.cross(v).normalized()
    let corners: [4] Vector3 = [origin, origin + u, origin + u + v, origin + v]
    for corner in corners
    {
        primitive.positions.add(corner)
        primitive.normals.add(normal)
    }

    let indices: [6] u32 = [first, first + 1, first + 2, first, first + 2, first + 3]
    primitive.indices.add(indices)
}

// Returns a primitive of material `material`.
func primitiveOf(material: u32)->Primitive
{
    var result: #returntype
    result.material = material
    return result
}

// Adds a sphere of radius `radius` around the origin, `rings` by `2 * rings` quads, to `primitive`.
func addSphere(primitive: *Primitive, radius: f32, rings: u32)
{
    let segments = rings * 2
    for ring in 0 to rings
    {
        let theta = cast(f32, ring) / cast(f32, rings) * Math.ConstF32.Pi
        for segment in 0 to segments
        {
            let phi    = cast(f32, segment) / cast(f32, segments) * Math.ConstF32.TwoPi
            let normal = Vector3{Math.sin(theta) * Math.cos(phi), Math.cos(theta), Math.sin(theta) * Math.sin(phi)}
            primitive.positions.add(normal * radius)
            primitive.normals.add(normal)
        }
    }

    for ring in rings
    {
        for segment in segments
        {
            let a = ring * (segments + 1) + segment
            let b = a + segments + 1
            let quad: [6] u32 = [a, a + 1, b, a + 1, b + 1, b]
            primitive.indices.add(quad)
        }
    }
}

// Places a mesh of `primitives` at the root of `scene`.
func placeMesh(scene: *Scene, primitives: #move Array!{Primitive})
{
    var mesh: Mesh
    mesh.primitives = #move primitives
    scene.nodes.add(Node{mesh: cast(u32, scene.meshes.count)})
    scene.roots.add(cast(u32, scene.nodes.count - 1))
    scene.meshes.add(#move mesh)
}

// Returns an equirectangular environment of uniform radiance `radiance`.
func uniformEnvironment(radiance: f32)->Pixel.Image
{
    var result = Pixel.Image.create(64, 32, .RGBF32)
    let texels = cast([*] f32, result.pixels.storage())
    for index in 64 * 32 * 3
    {
        texels[index] = radiance
    }

    return result
}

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
// white floor, which turns red near the red wall and green near the green one, and the image
// converges as samples accumulate.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    var renderer = expect Renderer.create(gpu)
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
    let nearRed   = image.pixelColor(6, 28)
    let nearGreen = image.pixelColor(25, 28)
    Console.printf("cornell: floor near red % % %, near green % % %\n", nearRed.r, nearRed.g, nearRed.b, nearGreen.r, nearGreen.g, nearGreen.b)
    Swag.require(nearRed.r > nearRed.g + 8 and nearGreen.g > nearGreen.r + 8)
    Swag.require(renderer.pathTracer.samples == 8 * 32)
}
