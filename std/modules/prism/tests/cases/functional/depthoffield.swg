#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

const Width  = 97_u32
const Height = 65_u32

// Three opaque charts at known axial distances. Every stripe, including the dark ones, has depth.
func focusCharts(camera: OrbitCamera)->Scene
{
    var scene: Scene
    scene.materials.add(Material{baseColor: {0.05, 0.05, 0.05, 1}, unlit: true})
    scene.materials.add(Material{baseColor: {0.9, 0.9, 0.9, 1}, unlit: true})
    var mesh: Mesh
    for distance, band in [0.06_f32, 0.12, 0.45]
    {
        let halfHeight = camera.halfHeightAt(distance)
        let halfWidth  = halfHeight * cast(f32, Width) / Height
        let z          = camera.distance - distance
        for stripe in 16_u32
        {
            let first     = cast(u32, band) * 32 + stripe * 2
            let last      = band == 2 and stripe == 15 ? Width : first + 2
            let left      = (cast(f32, first) * 2 / Width - 1) * halfWidth
            let right     = (cast(f32, last) * 2 / Width - 1) * halfWidth
            var primitive = Primitive{material: stripe & 1}
            primitive.positions.add([Vector3{left, -halfHeight, z}, {right, -halfHeight, z}, {right, halfHeight, z}, {left, halfHeight, z}])
            for _ in 4
            {
                primitive.normals.add({0, 0, 1})
            }

            primitive.indices.add([0_u32, 1, 2, 0, 2, 3])
            mesh.primitives.add(#move primitive)
        }
    }

    scene.meshes.add(#move mesh)
    scene.nodes.add(Node{mesh: 0})
    scene.roots.add(0)
    return scene
}

func stripeContrast(image: *const Pixel.Image, first: u32)->f32
{
    var result: f32
    for x in first until first + 14
    {
        let a = srgbValue(image.pixelColor(x, Height / 2).r)
        let b = srgbValue(image.pixelColor(x + 2, Height / 2).r)
        result += Math.abs(a - b)
    }

    return result / 14
}

// Projects an opaque quad at one axial distance, from a rectangle in output pixels.
func apertureQuad(mesh: *Mesh, camera: OrbitCamera, depth: f32, material: u32, bounds: Vector4)
{
    let vertical   = camera.halfHeightAt(depth)
    let horizontal = vertical * cast(f32, Width) / Height
    let left       = (bounds.x * 2 / Width - 1) * horizontal
    let right      = (bounds.z * 2 / Width - 1) * horizontal
    let top        = (1 - bounds.y * 2 / Height) * vertical
    let bottom     = (1 - bounds.w * 2 / Height) * vertical
    let z          = camera.distance - depth
    var quad       = Primitive{material: material}
    quad.positions.add([Vector3{left, bottom, z}, {right, bottom, z}, {right, top, z}, {left, top, z}])
    for _ in 4
    {
        quad.normals.add({0, 0, 1})
    }

    quad.indices.add([0_u32, 1, 2, 0, 2, 3])
    mesh.primitives.add(#move quad)
}

func apertureLights(camera: OrbitCamera)->Scene
{
    var scene: Scene
    var mesh:  Mesh
    scene.materials.add(Material{baseColor: {0, 0, 0, 1}, unlit: true})
    scene.materials.add(Material{baseColor: {4, 4, 4, 1}, unlit: true})
    apertureQuad(ref mesh, camera, 0.05, 0, {0, 0, 49, Height})
    apertureQuad(ref mesh, camera, 0.20, 0, {49, 0, Width, Height})
    apertureQuad(ref mesh, camera, 0.0499, 1, {23, 31, 26, 34})
    apertureQuad(ref mesh, camera, 0.1999, 1, {72, 31, 75, 34})
    scene.meshes.add(#move mesh)
    scene.nodes.add(Node{mesh: 0})
    scene.roots.add(0)
    return scene
}

// Focus and aperture affect both defocused fields.
#test
{
    let camera = OrbitCamera{nearClip: 0.03}
    var scene  = focusCharts(camera)
    var world: RenderWorld
    world.extract(ref scene)

    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device
    var renderer     = expect Renderer.create(gpu, {quality: .Reference, brdfTableSize: 16, brdfTableSamples: 32, cook: {enabled: false}})
    renderer.settings         = cpuRenderSettings()
    renderer.settings.samples = 4
    expect renderer.upload(ref scene)
    let display = expect gpu.createTarget({width: Width, height: Height})
    defer gpu.destroyTarget(display)

    expect renderer.render(ref world, camera, display, {0, 0, 0, 1})
    let sharp    = expect Prism.readTarget(gpu, display)
    let contrast = stripeContrast(ref sharp, 40)
    Swag.require(contrast > 0.35)

    renderer.settings.depthOfField = {enabled: true, aperture: 64, focusDistance: 0.12}
    expect renderer.render(ref world, camera, display, {0, 0, 0, 1})
    let stopped = expect Prism.readTarget(gpu, display)
    Swag.require(sharp.pixels.toSlice() == stopped.pixels.toSlice(), "subpixel defocus leaves the image intact")

    renderer.settings.depthOfField.aperture = 0.85
    expect renderer.render(ref world, camera, display, {0, 0, 0, 1})
    let blurred = expect Prism.readTarget(gpu, display)
    Swag.require(stripeContrast(ref blurred, 8) < contrast * 0.5, "the near chart blurs")
    Swag.require(stripeContrast(ref blurred, 72) < contrast * 0.5, "the far chart blurs")
    Swag.require(Math.abs(stripeContrast(ref blurred, 40) - contrast) < 0.02, "the focus plane stays sharp")

    renderer.settings.depthOfField.focusDistance = 0.06
    expect renderer.render(ref world, camera, display, {0, 0, 0, 1})
    let shifted = expect Prism.readTarget(gpu, display)
    Swag.require(stripeContrast(ref shifted, 8) > contrast * 0.95 and stripeContrast(ref shifted, 40) < contrast * 0.5)
}

// CoC lookup follows the G-buffer when temporal upscaling resolves the scene to a different size.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu:   IDevice = device
    let camera         = OrbitCamera{nearClip: 0.03}
    var scene          = focusCharts(camera)
    var world: RenderWorld
    world.extract(ref scene)
    var renderer = expect Renderer.create(gpu, {quality: .Reference, brdfTableSize: 16, brdfTableSamples: 32, cook: {enabled: false}})
    renderer.settings = cpuRenderSettings()
    renderer.settings.screenSpace.enabled  = true
    renderer.settings.screenSpace.antiAliasing.enabled = true
    renderer.settings.resolution.maxScale  = 0.75
    renderer.settings.resolution.upscaling = .Temporal
    expect renderer.upload(ref scene)
    let display = expect gpu.createTarget({width: Width, height: Height})
    defer gpu.destroyTarget(display)

    for _ in 6
    {
        expect renderer.render(ref world, camera, display, {0, 0, 0, 1})
    }

    let sharp = expect Prism.readTarget(gpu, display)
    renderer.settings.depthOfField = {enabled: true, aperture: 0.85, focusDistance: 0.12}
    for _ in 6
    {
        expect renderer.render(ref world, camera, display, {0, 0, 0, 1})
    }

    let blurred = expect Prism.readTarget(gpu, display)
    Swag.require(stripeContrast(ref blurred, 8) < stripeContrast(ref sharp, 8) * 0.65)
    Swag.require(stripeContrast(ref blurred, 72) < stripeContrast(ref sharp, 72) * 0.65)
    Swag.require(Math.abs(stripeContrast(ref blurred, 40) - stripeContrast(ref sharp, 40)) < 0.06)
}

// An isolated source fills the interior of its wide aperture, in both depth fields.
#test
{
    let camera = OrbitCamera{nearClip: 0.025, verticalFov: Angle.fromDegrees(30)}
    var scene  = apertureLights(camera)
    var world: RenderWorld
    world.extract(ref scene)
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device
    var renderer     = expect Renderer.create(gpu, {quality: .Reference, brdfTableSize: 16, brdfTableSamples: 32, cook: {enabled: false}})
    renderer.settings = cpuRenderSettings()
    renderer.settings.depthOfField = {enabled: true, aperture: 1.2, focusDistance: 0.07}
    expect renderer.upload(ref scene)
    let display = expect gpu.createTarget({width: Width, height: Height})
    defer gpu.destroyTarget(display)
    expect renderer.render(ref world, camera, display, {0, 0, 0, 1})
    let image = expect Prism.readTarget(gpu, display)
    for center in [24_s32, 73]
    {
        var minimum = 255_u8
        var maximum: u8
        for y in -11_s32 to 11
        {
            for x in -11_s32 to 11 where x * x + y * y <= 121
            {
                let value = image.pixelColor(center + x, 32 + y).r
                minimum = Math.min(minimum, value)
                maximum = Math.max(maximum, value)
            }
        }

        Swag.require(maximum > 6 and cast(f32, minimum) >= cast(f32, maximum) * 0.72,
                     Format.toString("Aperture at x=% has interior brightness % to %", center, minimum, maximum))
        Swag.require(image.pixelColor(center, 3).r <= 1 and image.pixelColor(center, 61).r <= 1, "light stays inside the disk")
    }
}

// Adding red light to one of two equal silhouettes must leave the blue background
// equally visible through both wide apertures.
#test
{
    let camera = OrbitCamera{nearClip: 0.025, verticalFov: Angle.fromDegrees(30)}
    var scene: Scene
    var mesh:  Mesh
    scene.materials.add(Material{baseColor: {0, 0.6, 0.9, 1}, unlit: true})
    scene.materials.add(Material{baseColor: {0, 0, 0, 1}, unlit: true})
    scene.materials.add(Material{baseColor: {0, 0, 0, 1}, emissive: {40, 0, 0}, visibleEmissionOnly: true})
    apertureQuad(ref mesh, camera, 0.07, 0, {0, 0, Width, Height})
    apertureQuad(ref mesh, camera, 0.05, 1, {16, 16, 32, 32})
    apertureQuad(ref mesh, camera, 0.05, 1, {64, 16, 80, 32})
    apertureQuad(ref mesh, camera, 0.0499, 2, {28, 28, 32, 32})
    apertureQuad(ref mesh, camera, 0.0499, 1, {76, 28, 80, 32})
    scene.meshes.add(#move mesh)
    scene.nodes.add(Node{mesh: 0})
    scene.roots.add(0)
    var world: RenderWorld
    world.extract(ref scene)
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, brdfTableSize: 16, brdfTableSamples: 32, cook: {enabled: false}})
    renderer.settings = cpuRenderSettings()
    renderer.settings.depthOfField = {enabled: true, aperture: 1.2, focusDistance: 0.07}
    expect renderer.upload(ref scene)
    let display = expect gpu.createTarget({width: Width, height: Height})
    defer gpu.destroyTarget(display)
    expect renderer.render(ref world, camera, display, {0, 0, 0, 1})
    let image = expect Prism.readTarget(gpu, display)
    Swag.require(image.pixelColor(30, 30).r > 30 and image.pixelColor(78, 30).r <= 1, "the lamp adds red light")
    var blueDifference: s32
    for y in 6_u32 until 43
    {
        for x in 12_u32 until 38
        {
            let lit  = cast(s32, image.pixelColor(x, y).b)
            let dark = cast(s32, image.pixelColor(x + 48, y).b)
            blueDifference = Math.max(blueDifference, Math.abs(lit - dark))
        }
    }

    Swag.require(blueDifference <= 2, Format.toString("the lamp moves the aperture's foreground coverage by % blue levels", blueDifference))
}

// A focused line stays visible through the uncovered part of a blurred post.
#test
{
    let camera = OrbitCamera{nearClip: 0.025, verticalFov: Angle.fromDegrees(30)}
    var scene: Scene
    var mesh:  Mesh
    scene.materials.add(Material{baseColor: {0.02, 0.02, 0.02, 1}, unlit: true})
    scene.materials.add(Material{baseColor: {0.85, 0.85, 0.85, 1}, unlit: true})
    scene.materials.add(Material{baseColor: {0, 0, 0, 1}, unlit: true})
    apertureQuad(ref mesh, camera, 0.07, 0, {0, 0, Width, Height})
    apertureQuad(ref mesh, camera, 0.0699, 1, {8, 26, 89, 34})
    apertureQuad(ref mesh, camera, 0.05, 2, {43, 4, 53, 61})
    scene.meshes.add(#move mesh)
    scene.nodes.add(Node{mesh: 0})
    scene.roots.add(0)
    var world: RenderWorld
    world.extract(ref scene)
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, brdfTableSize: 16, brdfTableSamples: 32, cook: {enabled: false}})
    renderer.settings = cpuRenderSettings()
    renderer.settings.depthOfField = {enabled: true, aperture: 1.2, focusDistance: 0.07}
    expect renderer.upload(ref scene)
    let display = expect gpu.createTarget({width: Width, height: Height})
    defer gpu.destroyTarget(display)
    expect renderer.render(ref world, camera, display, {0, 0, 0, 1})
    let image = expect Prism.readTarget(gpu, display)

    let visible = srgbValue(image.pixelColor(16, 29).r)
    let through = srgbValue(image.pixelColor(48, 29).r)
    Swag.require(through > visible * 0.6, "the line continues through the blurred post")
    let outside = srgbValue(image.pixelColor(48, 20).r)
    Swag.require(outside < visible * 0.06, "the line stays in focus around the post")
}
