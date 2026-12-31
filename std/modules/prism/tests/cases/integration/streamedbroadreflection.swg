#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

private func reflectionTexel(camera: OrbitCamera, at: Vector3, width, height: u32)->struct {x: s32, y: s32}
{
    let eye = camera.position()
    let mirror = Vector3{at.x, -at.y, at.z}
    let floor = eye + (mirror - eye) * (eye.y / (eye.y - mirror.y))
    return tracedPixelOf(camera, floor, width, height)
}

private func historyReading(gpu: IDevice, renderer: *const Renderer, name: string)->Pixel.Image
{
    for resource in renderer.graph.resources where resource.name == name and not resource.previous and resource.texture.isValid()
    {
        return expect readTexture(gpu, {resource.texture})
    }

    Swag.require(false, name)
    return {}
}

// Screen coordinates are top down. The history texture follows the render viewport.
private func meanValue(image: Pixel.Image, x, y: s32)->Vector4
{
    var result: Vector4
    for row in -2_s32 to 2
    {
        for column in -2_s32 to 2
        {
            result += texelAt(image, x + column, image.height - 1 - y - row)
        }
    }

    return result / 25
}

// Publishes a known color without depending on the streaming scheduler's mip choices.
private func publishColor(gpu: IDevice, renderer: *Renderer, pixels: [4] u8)
{
    let texture    = expect gpu.createTexture({width: 1, height: 1, format: .Rgba8Srgb, mipmaps: false}, pixels)
    let descriptor = expect gpu.createTextureDescriptor(texture)
    renderer.swapImageTextures(0, [ImageReplacement{texture, descriptor}, {}])
}

// A mature broad reflection changes when the new color reaches its rays.
// The neighboring reflector keeps accumulating the same unmoved panel.
#[Swag.TestTag("integration.renderer.vulkan.streamedreflectionhistory")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not ScreenSpaceLighting.supports(gpu.features())
    {
        reportSkippedCase()
        return
    }

    let path = writeLevelsFile()
    defer catch File.delete(path.toString())
    var scene = texturedSquares(2, {magFilter: .Nearest, minFilter: .Nearest, mipmapFilter: .None})
    for i in 2
    {
        scene.nodes[i].translation = {i == 0 ? -1.05 : 1.05, 0.80, 0}
        for ref position in scene.meshes[i].primitives[0].positions
        {
            deref position = deref position * 0.62
        }
    }

    addImageFile(ref scene, path)
    var unchanged = Pixel.Image.create(1, 1, .RGBA8)
    unchanged.fill(Pixel.Color.fromRgb(255, 0, 0))
    scene.images.add(#move unchanged)
    var floor: Primitive
    floor.positions.add([{-4, 0, 4}, {4, 0, 4}, {4, 0, -4}, {-4, 0, -4}])
    floor.normals.add([{0, 1, 0}, {0, 1, 0}, {0, 1, 0}, {0, 1, 0}])
    floor.indices.add([0, 1, 2, 0, 2, 3])
    floor.material = 2
    var mesh: Mesh
    mesh.primitives.add(#move floor)
    scene.meshes.add(#move mesh)
    scene.materials.add(Material{metallic: 1, roughness: 0.25, doubleSided: true})
    scene.nodes.add(Node{mesh: 2})
    scene.roots.add(2)

    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}, brdfTableSize: 8, brdfTableSamples: 4})
    renderer.settings = cpuRenderSettings()
    renderer.settings.screenSpace.enabled = true
    renderer.settings.screenSpace.reflections = {enabled: true, resolution: .Full, samples: 8}
    expect renderer.upload(ref scene)
    publishColor(gpu, ref renderer, [0, 230, 0, 255])
    var world: RenderWorld
    world.extract(ref scene)
    const Width  = 128_u32
    const Height = 96_u32
    let target = expect gpu.createTarget({width: Width, height: Height})
    defer gpu.destroyTarget(target)
    let camera = OrbitCamera{target: {0, 0.5, 0}, distance: 4, pitch: Angle.fromDegrees(25), sceneRadius: 5}
    for _ in 32
    {
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    }

    let edited = reflectionTexel(camera, scene.nodes[0].translation, Width, Height)
    let stable = reflectionTexel(camera, scene.nodes[1].translation, Width, Height)
    let oldLight = historyReading(gpu, ref renderer, "reflections")
    let oldState = historyReading(gpu, ref renderer, "reflection history length")
    let oldTint  = meanValue(oldLight, edited.x, edited.y)
    let control  = meanValue(oldLight, stable.x, stable.y)
    let controlAge = meanValue(oldState, stable.x, stable.y).x
    Swag.require(oldTint.y > 0.4 and meanValue(oldState, edited.x, edited.y).x > 12)
    Swag.require(control.x > 0.4 and controlAge > 12)

    publishColor(gpu, ref renderer, [0, 0, 255, 255])
    // The rays of the first frame still read the previous frame's color.
    for _ in 2
    {
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    }
    let newLight = historyReading(gpu, ref renderer, "reflections")
    let newState = historyReading(gpu, ref renderer, "reflection history length")
    let tint     = meanValue(newLight, edited.x, edited.y)
    let newAge   = meanValue(newState, edited.x, edited.y).x
    Swag.require(tint.z > 0.65 and tint.y < 0.08 and newAge < 3,
                 Format.toString("edited reflection kept % samples and has color %", newAge, tint))
    Swag.require(Math.abs(meanValue(newLight, stable.x, stable.y).x - control.x) < 0.06)
    Swag.require(meanValue(newState, stable.x, stable.y).x > controlAge)
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}
