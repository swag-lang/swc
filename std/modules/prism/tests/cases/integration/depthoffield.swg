#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Draw an opaque rectangle at a known depth and at a fixed size in output pixels.
func apertureQuad(mesh: *Mesh, camera: OrbitCamera, depth: f32, material: u32, bounds: Vector4, width, height: u32)
{
    let vertical   = camera.halfHeightAt(depth)
    let horizontal = vertical * cast(f32, width) / height
    let left       = (bounds.x * 2 / width - 1) * horizontal
    let right      = (bounds.z * 2 / width - 1) * horizontal
    let bottom     = (1 - bounds.w * 2 / height) * vertical
    let top        = (1 - bounds.y * 2 / height) * vertical
    var quad       = primitiveOf(material)
    addQuad(ref quad, {left, bottom, camera.distance - depth}, {right - left, 0, 0}, {0, top - bottom, 0})
    mesh.primitives.add(#move quad)
}

// A 50 mm lens at f/1.8 focused at two meters spreads a far point by about 31 pixels at 2160p.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const TallWidth  = 145_u32
    const TallHeight = 2160_u32
    let camera = OrbitCamera{distance: 2, sceneRadius: 65, nearClip: 0.03, verticalFov: Angle.fromDegrees(26.99147)}
    let x = cast(f32, TallWidth / 2)
    let y = cast(f32, TallHeight / 2)
    var scene: Scene
    var mesh:  Mesh
    scene.materials.add(Material{baseColor: {0, 0, 0, 1}, unlit: true})
    scene.materials.add(Material{baseColor: {20, 20, 20, 1}, unlit: true})
    apertureQuad(ref mesh, camera, 60, 0, {0, 0, TallWidth, TallHeight}, TallWidth, TallHeight)
    apertureQuad(ref mesh, camera, 59.9, 1, {x - 3, y - 3, x + 3, y + 3}, TallWidth, TallHeight)
    scene.meshes.add(#move mesh)
    scene.nodes.add(Node{mesh: 0})
    scene.roots.add(0)
    var world: RenderWorld
    world.extract(ref scene)

    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not DepthOfField.supports(gpu.features(), 1)
    {
        reportSkippedCase()
        return
    }

    var renderer = expect Renderer.create(gpu, {quality: .Reference, brdfTableSize: 8, brdfTableSamples: 4, cook: {enabled: false}})
    renderer.settings = cpuRenderSettings()
    renderer.settings.exposure     = {1}
    renderer.settings.depthOfField = {enabled: true, aperture: 1.8, focusDistance: 2}
    expect renderer.upload(ref scene)
    let display = expect gpu.createTarget({width: TallWidth, height: TallHeight})
    defer gpu.destroyTarget(display)
    expect renderer.render(ref world, camera, display, {0, 0, 0, 1})
    let image = expect Prism.readTarget(gpu, display)

    var energy, moment: f64
    for dy in -45_s32 to 45
    {
        for dx in -45_s32 to 45
        {
            let light = srgbValue(image.pixelColor(cast(s32, x) + dx, cast(s32, y) + dy).r)
            energy += light
            moment += light * (dx * dx + dy * dy)
        }
    }

    Swag.require(energy > 100, "the point light is visible in the aperture")
    let radius = Math.sqrt(2 * moment / energy)
    Swag.check(Math.abs(radius - 31) < 3, Format.toString("the far disk's equivalent radius is % pixels", radius))
}

// An infinitesimal focus change must not trade one sparse pattern of
// background highlights for another as the aperture's tap count grows.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Width  = 145_u32
    const Height = 129_u32
    const Depth  = 30_f32
    const Stop   = 1.4_f32
    const Focal  = 0.05_f32
    const Scale  = Focal * Focal * Height / (4 * 0.024 * Stop)
    let camera   = OrbitCamera{distance: 2, sceneRadius: 40, nearClip: 0.03,
                                verticalFov: Angle.fromDegrees(26.99147)}
    var scene: Scene
    var mesh:  Mesh
    scene.materials.add(Material{baseColor: {0, 0, 0, 1}, unlit: true})
    scene.materials.add(Material{baseColor: {4, 4, 4, 1}, unlit: true})
    apertureQuad(ref mesh, camera, Depth, 0, {0, 0, Width, Height}, Width, Height)
    apertureQuad(ref mesh, camera, Depth - 0.01, 1, {72, 64, 74, 66}, Width, Height)
    scene.meshes.add(#move mesh)
    scene.nodes.add(Node{mesh: 0})
    scene.roots.add(0)
    var world: RenderWorld
    world.extract(ref scene)

    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not DepthOfField.supports(gpu.features(), 1)
    {
        reportSkippedCase()
        return
    }

    var renderer = expect Renderer.create(gpu, {quality: .Reference, brdfTableSize: 8, brdfTableSamples: 4, cook: {enabled: false}})
    renderer.settings = cpuRenderSettings()
    renderer.settings.exposure     = {1}
    renderer.settings.depthOfField = {enabled: true, aperture: Stop}
    expect renderer.upload(ref scene)
    let display = expect gpu.createTarget({width: Width, height: Height})
    defer gpu.destroyTarget(display)

    for transition in [3_f32, 6_f32]
    {
        var images: [2] Pixel.Image
        for offset, index in [-0.025_f32, 0.025_f32]
        {
            let radius = transition + offset
            renderer.settings.depthOfField.focusDistance = (Scale + radius * Focal) / (radius + Scale / Depth)
            expect renderer.render(ref world, camera, display, {})
            images[index] = expect Prism.readTarget(gpu, display)
        }

        var energy, change: f32
        for y in 42 until 88
        {
            for x in 49 until 97
            {
                let before = srgbValue(images[0].pixelColor(x, y).r)
                let after  = srgbValue(images[1].pixelColor(x, y).r)
                energy += (before + after) * 0.5
                change += Math.abs(after - before)
            }
        }

        Swag.require(energy > 2, "the HDR source must contribute to both frames")
        Swag.check(change < 0.28 * energy,
                   Format.toString("far aperture radius % relocates % of the highlight energy", transition, change / energy))
    }

    Swag.require(device.stats().stateMismatches == 0)
}

// Sharpen the detail on the focus plane without restoring contrast to aperture edges.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    const Width  = 321_u32
    const Height = 181_u32
    let camera   = OrbitCamera{distance: 1.15, sceneRadius: 40, nearClip: 0.03, verticalFov: Angle.fromDegrees(26.99147)}
    var scene: Scene
    var mesh:  Mesh
    scene.materials.add(Material{baseColor: {0.016, 0.027, 0.04, 1}, unlit: true})
    scene.materials.add(Material{baseColor: {0, 0, 0, 1}, emissive: {28, 8, 2}, visibleEmissionOnly: true})
    scene.materials.add(Material{baseColor: {0.62, 0.49, 0.22, 1}, unlit: true})
    apertureQuad(ref mesh, camera, 33, 0, {0, 0, Width, Height}, Width, Height)
    apertureQuad(ref mesh, camera, 31, 1, {56, 70, 61, 110}, Width, Height)
    apertureQuad(ref mesh, camera, 1.15, 0, {161, 24, 305, 155}, Width, Height)
    for stripe in 16
    {
        let x = cast(f32, 170 + stripe * 8)
        apertureQuad(ref mesh, camera, 1.15, 2, {x, 45, x + 3, 130}, Width, Height)
    }

    scene.meshes.add(#move mesh)
    scene.nodes.add(Node{mesh: 0})
    scene.roots.add(0)
    var world: RenderWorld
    world.extract(ref scene)

    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not DepthOfField.supports(gpu.features(), 1) or not Upscaler.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    var renderer = expect Renderer.create(gpu, {quality: .Reference, brdfTableSize: 8, brdfTableSamples: 4, cook: {enabled: false}})
    renderer.settings = cpuRenderSettings()
    renderer.settings.exposure     = {1}
    renderer.settings.depthOfField = {enabled: true, aperture: 1.35, focusDistance: 1.15}
    renderer.settings.resolution   = {maxScale: 0.8, upscaling: .Spatial}
    expect renderer.upload(ref scene)
    let display = expect gpu.createTarget({width: Width, height: Height})
    defer gpu.destroyTarget(display)

    expect renderer.render(ref world, camera, display, {})
    let unsharpened = expect Prism.readTarget(gpu, display)

    renderer.settings.resolution.sharpness = 0.75
    expect renderer.render(ref world, camera, display, {})
    let sharpened = expect Prism.readTarget(gpu, display)

    // The light must produce a visible aperture, and none of its interior or falloff may change.
    Swag.require(unsharpened.pixelColor(58, 90).r > 155)
    var defocusChanges, detailChanges: u32
    for y in 45 until 130
    {
        for x in 30 until 95
        {
            if sharpened.pixelColor(x, y) != unsharpened.pixelColor(x, y)
            {
                defocusChanges += 1
            }
        }

        for x in 168 until 297
        {
            if sharpened.pixelColor(x, y) != unsharpened.pixelColor(x, y)
            {
                detailChanges += 1
            }
        }
    }

    Swag.check(defocusChanges == 0, Format.toString("sharpening changed % defocused pixels", defocusChanges))
    Swag.require(detailChanges > 100, "sharpening still restores contrast on the focus plane")
    Swag.require(device.stats().stateMismatches == 0)
}
