#global #[Swag.StrictSafety]
#global private

using Core, Core.Math, Gpu.Vulkan

// Builds a unit cube centered on the origin with one red material and no normals.
func redCube()->Prism.Scene
{
    var result:    #returntype
    var primitive: Prism.Primitive
    for corner in 8
    {
        primitive.positions.add({(corner & 1) ? 0.5 : -0.5, (corner & 2) ? 0.5 : -0.5, (corner & 4) ? 0.5 : -0.5})
    }

    // Two counter-clockwise triangles per face, seen from outside.
    let faces: [36] u32 = [0, 2, 3, 0, 3, 1, 4, 5, 7, 4, 7, 6, 0, 1, 5, 0, 5, 4,
                           2, 6, 7, 2, 7, 3, 0, 4, 6, 0, 6, 2, 1, 3, 7, 1, 7, 5]
    primitive.indices.add(faces)
    primitive.material = 0

    var mesh: Prism.Mesh
    mesh.primitives.add(#move primitive)
    result.meshes.add(#move mesh)
    result.materials.add(Prism.Material{baseColor: {0.8, 0.05, 0.05, 1}, metallic: 0, roughness: 0.5})
    result.nodes.add(Prism.Node{mesh: 0})
    result.roots.add(0)
    return result
}

// A framed cube covers the center of the target in its own color and leaves the corners clear.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device

    var scene    = redCube()
    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    expect renderer.upload(ref scene)
    var world: Prism.RenderWorld
    world.extract(ref scene)

    var camera: Prism.OrbitCamera
    camera.yaw   = Angle.fromDegrees(30)
    camera.pitch = Angle.fromDegrees(20)
    camera.fit(scene.bounds())

    let target = expect gpu.createTarget({width: 64, height: 48})
    defer gpu.destroyTarget(target)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let image = expect Prism.readTarget(gpu, target)

    let center = image.pixelColor(32, 24)
    Swag.require(center.r > 60 and center.r > center.g * 2 and center.r > center.b * 2)
    Swag.require(image.pixelColor(1, 1).argb == Pixel.Argb.Black)

    // The neutral preview keeps the material readable with no illumination at all.
    renderer.settings.environmentIntensity = 0
    renderer.settings.exposure = Exposure{}.compensated(-8)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let dark = expect Prism.readTarget(gpu, target)
    Swag.require(dark.pixelColor(32, 24).r < 10)

    renderer.settings.neutralLighting = true
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let preview = expect Prism.readTarget(gpu, target)
    let bright  = preview.pixelColor(32, 24)
    Swag.require(bright.r > 150 and bright.g > 65 and bright.b > 65 and bright.r > bright.g)

    // A colored lamp, the environment and manual exposure cannot change the neutral preview.
    scene.lights.add(Light{kind: .Point, color: {0, 1, 0}, intensity: 30, range: 10})
    scene.roots.add(cast(u32, scene.nodes.count))
    scene.nodes.add(Node{light: 0, translation: {1, 1, 1}})
    world.extract(ref scene)
    renderer.settings.environmentIntensity = 2
    renderer.settings.exposure = Exposure{}.compensated(8)
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let previewWithLight = expect Prism.readTarget(gpu, target)
    Swag.require(previewWithLight.pixelColor(32, 24).argb == bright.argb)
}

// Draws `scene` from the front into a fresh renderer and returns the color at the image center.
func frontColor(gpu: Prism.IDevice, scene: *const Prism.Scene)->Pixel.Color fail
{
    var renderer = try Prism.Renderer.create(gpu, {quality: .Reference})
    try renderer.upload(scene)
    var world: Prism.RenderWorld
    world.extract(scene)

    var camera: Prism.OrbitCamera
    camera.fit(scene.bounds())

    let target = try gpu.createTarget({width: 32, height: 32})
    defer gpu.destroyTarget(target)
    try renderer.render(ref world, camera, target, {0, 0, 0, 1})
    let image = try Prism.readTarget(gpu, target)
    return image.pixelColor(16, 16)
}

// Returns the summed channel distance between two colors.
func distance(a, b: Pixel.Color)->s32
{
    return Math.abs(cast(s32, a.r) - b.r) + Math.abs(cast(s32, a.g) - b.g) + Math.abs(cast(s32, a.b) - b.b)
}

// Each material map of the fixture visibly changes the shaded quad, and tangents generated from
// the texture coordinates shade it like the tangents stored in the file.
#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device

    var scene    = expect Prism.Scene.load(testFixturePath("materialmaps.gltf"))
    let mapped   = expect frontColor(gpu, ref scene)
    let material = ref scene.materials[0]

    // Removes one map, measures how far the center moves, then puts the map back.
    func withoutMap(gpu: Prism.IDevice, scene: *Prism.Scene, material: *Prism.Material, slot: Prism.TextureSlot, mapped: Pixel.Color)->s32
    {
        let reference = material.texture(slot)
        material.setTexture(slot, {})
        defer material.setTexture(slot, reference)
        return distance(assume frontColor(gpu, scene), mapped)
    }

    Swag.require(withoutMap(gpu, ref scene, material, .BaseColor, mapped) > 24)
    Swag.require(withoutMap(gpu, ref scene, material, .MetallicRoughness, mapped) > 24)
    Swag.require(withoutMap(gpu, ref scene, material, .Normal, mapped) > 24)
    Swag.require(withoutMap(gpu, ref scene, material, .Occlusion, mapped) > 24)
    Swag.require(withoutMap(gpu, ref scene, material, .Emissive, mapped) > 24)

    // The normal map also tilts along the bitangent, so a wrong bitangent sign would show.
    scene.meshes[0].primitives[0].tangents.clear()
    Swag.require(scene.meshes[0].primitives[0].generateTangents())
    let generated = expect frontColor(gpu, ref scene)
    Swag.require(distance(generated, mapped) <= 3)
}

// Each quality tier must keep the authored hue through exposure, bloom and
// reconstruction. Exercise a fresh history and its reuse at an odd target size.
#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu:   IDevice = device
    let scene = redCube()
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let target = expect gpu.createTarget({width: 97, height: 73})
    defer gpu.destroyTarget(target)
    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    for quality in [RenderQuality.UltraHigh, .Low, .Medium, .High, .Reference]
    {
        renderer.settings.setQuality(quality)
        expect renderer.upload(ref scene)
        for _ in 2
        {
            expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        }

        let image  = expect Prism.readTarget(gpu, target)
        let center = image.pixelColor(48, 36)
        Swag.require(center.r > 60 and center.r > center.g and center.r > center.b)
        Swag.require(image.pixelColor(1, 1).r < center.r)
    }
}
