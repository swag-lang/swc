#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Builds a scene of one square facing +Z, two units wide, drawn with `material`. The first
// texture coordinate set maps the image upright; the second mirrors it left to right.
func square(material: Prism.Material)->Prism.Scene
{
    var result: #returntype
    var primitive: Prism.Primitive
    let corners: [4] Vector3 = [{-1, -1, 0}, {1, -1, 0}, {1, 1, 0}, {-1, 1, 0}]
    primitive.positions.add(corners)
    for 4
    {
        primitive.normals.add({0, 0, 1})
    }

    let upright: [4] Vector2  = [{0, 1}, {1, 1}, {1, 0}, {0, 0}]
    let mirrored: [4] Vector2 = [{1, 1}, {0, 1}, {0, 0}, {1, 0}]
    var first:  Array!{Vector2}
    var second: Array!{Vector2}
    first.add(upright)
    second.add(mirrored)
    primitive.texCoordSets.add(#move first)
    primitive.texCoordSets.add(#move second)

    let indices: [6] u32 = [0, 1, 2, 0, 2, 3]
    primitive.indices.add(indices)
    primitive.material = 0

    var mesh: Prism.Mesh
    mesh.primitives.add(#move primitive)
    result.meshes.add(#move mesh)
    result.materials.add(material)
    result.nodes.add(Prism.Node{mesh: 0})
    result.roots.add(0)
    return result
}

// Adds a two-texel image, red on the left and green on the right, read without filtering.
func addRedGreenTexture(scene: *Prism.Scene)
{
    let texels: [8] u8 = [255, 0, 0, 255, 0, 255, 0, 255]
    scene.images.add(Pixel.Image.create(2, 1, .RGBA8, texels))
    scene.samplers.add(Prism.Sampler{magFilter: .Nearest, minFilter: .Nearest, mipmapFilter: .None})
    scene.textures.add(Prism.Texture{image: 0, sampler: 0})
}

// Uploads `scene` into `renderer`, draws it from the front on black, and reads the result.
func drawn(gpu: Prism.IDevice, renderer: *Prism.Renderer, scene: *const Prism.Scene)->Pixel.Image fail
{
    try renderer.upload(scene)
    var world: Prism.RenderWorld
    world.extract(scene)

    var camera: Prism.OrbitCamera
    camera.fit(scene.bounds())

    let target = try gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    try renderer.render(ref world, camera, target, {0, 0, 0, 1})
    return try gpu.readTarget(target)
}

// Returns the largest channel distance between two colors.
func channelDistance(a, b: Pixel.Color)->s32
{
    let red   = Math.abs(cast(s32, a.r) - b.r)
    let green = Math.abs(cast(s32, a.g) - b.g)
    let blue  = Math.abs(cast(s32, a.b) - b.b)
    return Math.max(red, Math.max(green, blue))
}

// Returns an equirectangular image of uniform unit radiance.
func whiteFurnace()->Pixel.Image
{
    const Width  = 64
    const Height = 32
    var result   = Pixel.Image.create(Width, Height, .RGBF32)
    let texels   = cast([*] f32, result.pixels.storage())
    for index in Width * Height * 3
    {
        texels[index] = 1
    }

    return result
}

// Under a uniform white environment, a white surface reflects as much light as it receives:
// a dielectric exactly, since its diffuse and specular lobes split the same radiance, and a
// smooth metal up to the energy single scattering loses. Both match an unlit white surface,
// which shows the environment's radiance unchanged.
#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    let device = expect Prism.OglDevice.open()
    defer Prism.OglDevice.close(device)
    let gpu: Prism.IDevice = device

    var renderer = expect Prism.Renderer.create(gpu)
    renderer.settings.toneMapper = .Clamp
    renderer.settings.exposure   = {0.5}
    expect renderer.setEnvironment(whiteFurnace(), {cubeSize: 32, specularSize: 32, specularLowestSize: 4, specularSamples: 256,
                                                    irradianceSize: 16, sheenSize: 16, sheenSamples: 16})

    var unlit = square(Prism.Material{unlit: true})
    let white = expect drawn(gpu, ref renderer, ref unlit)
    let reference = white.pixelColor(32, 32)
    Swag.require(reference.r > 150 and reference.r < 230 and reference.r == reference.g and reference.g == reference.b)

    var dielectric = square(Prism.Material{metallic: 0, roughness: 0.5})
    let diffuse    = expect drawn(gpu, ref renderer, ref dielectric)
    Swag.require(channelDistance(diffuse.pixelColor(32, 32), reference) <= 3)

    var metal    = square(Prism.Material{metallic: 1, roughness: 0.2})
    let specular = expect drawn(gpu, ref renderer, ref metal)
    let shiny    = specular.pixelColor(32, 32)
    Swag.require(channelDistance(shiny, reference) <= 10 and shiny.r <= reference.r + 2)
}

// A masked surface is cut out where its alpha is below the cutoff and fully opaque elsewhere,
// with alpha to coverage under multisampling as with the cutoff test without it.
#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    let device = expect Prism.OglDevice.open()
    defer Prism.OglDevice.close(device)
    let gpu: Prism.IDevice = device

    var renderer = expect Prism.Renderer.create(gpu)
    renderer.settings.toneMapper = .Clamp
    var opaque    = square(Prism.Material{unlit: true})
    let reference = (expect drawn(gpu, ref renderer, ref opaque)).pixelColor(32, 32)

    let samples: [2] u32 = [1, 4]
    for count in samples
    {
        renderer.settings.samples = count

        var hidden = square(Prism.Material{baseColor: {1, 1, 1, 0.4}, unlit: true, alphaMode: .Mask, alphaCutoff: 0.5})
        let cut    = (expect drawn(gpu, ref renderer, ref hidden)).pixelColor(32, 32)
        Swag.require(cut.argb == Pixel.Argb.Black)

        var shown = square(Prism.Material{baseColor: {1, 1, 1, 0.4}, unlit: true, alphaMode: .Mask, alphaCutoff: 0.3})
        let kept  = (expect drawn(gpu, ref renderer, ref shown)).pixelColor(32, 32)
        Swag.require(channelDistance(kept, reference) <= 1)
    }
}

// A blended surface covers the background in proportion to its alpha. The output pass mixes
// the scene's coverage over the background color after tone mapping, so half a white surface
// over black shows at half the display value of a whole one.
#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    let device = expect Prism.OglDevice.open()
    defer Prism.OglDevice.close(device)
    let gpu: Prism.IDevice = device

    var renderer = expect Prism.Renderer.create(gpu)
    renderer.settings.toneMapper = .Clamp

    var blended = square(Prism.Material{baseColor: {1, 1, 1, 0.5}, unlit: true, alphaMode: .Blend})
    let half    = (expect drawn(gpu, ref renderer, ref blended)).pixelColor(32, 32)

    var opaque = square(Prism.Material{unlit: true})
    let whole  = (expect drawn(gpu, ref renderer, ref opaque)).pixelColor(32, 32)
    Swag.require(whole.r == 255 and channelDistance(half, {r: 128, g: 128, b: 128, a: 255}) <= 2)
}

// A texture transform and a second coordinate set both move where texels land: an offset of
// half the image swaps the two texels, and so does reading the mirrored set.
#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    let device = expect Prism.OglDevice.open()
    defer Prism.OglDevice.close(device)
    let gpu: Prism.IDevice = device

    var renderer = expect Prism.Renderer.create(gpu)
    renderer.settings.toneMapper = .Clamp

    var scene = square(Prism.Material{unlit: true})
    addRedGreenTexture(ref scene)
    scene.materials[0].setTexture(.BaseColor, {texture: 0})
    let plain = expect drawn(gpu, ref renderer, ref scene)
    let left  = plain.pixelColor(22, 32)
    let right = plain.pixelColor(42, 32)
    Swag.require(left.r > 200 and left.g < 40 and right.g > 200 and right.r < 40 or
                 left.g > 200 and left.r < 40 and right.r > 200 and right.g < 40)

    scene.materials[0].setTexture(.BaseColor, {texture: 0, transform: {offset: {0.5, 0}}})
    let shifted = expect drawn(gpu, ref renderer, ref scene)
    Swag.require(channelDistance(shifted.pixelColor(22, 32), right) <= 1)
    Swag.require(channelDistance(shifted.pixelColor(42, 32), left) <= 1)

    scene.materials[0].setTexture(.BaseColor, {texture: 0, texCoord: 1})
    let mirrored = expect drawn(gpu, ref renderer, ref scene)
    Swag.require(channelDistance(mirrored.pixelColor(22, 32), right) <= 1)
    Swag.require(channelDistance(mirrored.pixelColor(42, 32), left) <= 1)
}

// Vertex colors multiply the base color.
#[Swag.TestTag("integration.renderer.opengl")]
#test
{
    let device = expect Prism.OglDevice.open()
    defer Prism.OglDevice.close(device)
    let gpu: Prism.IDevice = device

    var renderer = expect Prism.Renderer.create(gpu)
    renderer.settings.toneMapper = .Clamp

    var scene = square(Prism.Material{baseColor: {1, 1, 0, 1}, unlit: true})
    for 4
    {
        scene.meshes[0].primitives[0].colors.add({0, 1, 1, 1})
    }

    let color = (expect drawn(gpu, ref renderer, ref scene)).pixelColor(32, 32)
    Swag.require(color.r < 8 and color.g > 240 and color.b < 8)
}
