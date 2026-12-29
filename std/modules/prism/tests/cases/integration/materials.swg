#global private

using Core, Core.Math

// Builds a scene of one square facing +Z, two units wide, drawn with `material`. The first
// texture coordinate set maps the image upright; the second mirrors it left to right.
func square(material: Prism.Material)->Prism.Scene
{
    var result:    #returntype
    var primitive: Prism.Primitive
    let corners:   [4] Vector3 = [{-1, -1, 0}, {1, -1, 0}, {1, 1, 0}, {-1, 1, 0}]
    primitive.positions.add(corners)
    for _ in 4
    {
        primitive.normals.add({0, 0, 1})
    }

    let upright:  [4] Vector2 = [{0, 1}, {1, 1}, {1, 0}, {0, 0}]
    let mirrored: [4] Vector2 = [{1, 1}, {0, 1}, {0, 0}, {1, 0}]
    var first:    Array!{Vector2}
    var second:   Array!{Vector2}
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
    return try Prism.readTarget(gpu, target)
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
    var result = Pixel.Image.create(Width, Height, .RGBF32)
    let texels = cast([*] f32, result.pixels.storage())
    for index in Width * Height * 3
    {
        texels[index] = 1
    }

    return result
}

// Read the projection back from the GPU. The two halves sample opposite ends of
// the decal, and a point outside the box keeps the blue paint of the receiver.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    renderer.settings.solarSky.enabled = false
    renderer.settings.toneMapper       = .Clamp
    renderer.settings.exposure         = {0.5}
    expect renderer.setEnvironment(whiteFurnace(), {cubeSize: 32, specularSize: 32, specularLowestSize: 4, specularSamples: 256,
                                                    irradianceSize: 16, sheenSize: 16, sheenSamples: 16})
    var scene = square(Prism.Material{baseColor: {0, 0, 1, 1}, metallic: 0})
    addRedGreenTexture(ref scene)
    var paint = Prism.Material{metallic: 0}
    paint.setTexture(.BaseColor, {texture: 0})
    scene.materials.add(paint)
    var box = Matrix4x4.createScale({0.5, 1, 0.5})
    box.m[0, 0] = 0
    box.m[2, 2] = 0
    box.m[0, 2] = -0.5
    box.m[2, 0] = 0.5
    scene.decals.add(Prism.Decal{boxToWorld: box, material: 1})
    let image = expect drawn(gpu, ref renderer, ref scene)
    let left  = image.pixelColor(27, 32)
    let right = image.pixelColor(37, 32)
    let edge  = image.pixelColor(48, 32)
    Swag.require(left.r > 150 and left.g < 100 and left.b < 100)
    Swag.require(right.g > 150 and right.r < 100 and right.b < 100)
    Swag.require(edge.b > 150 and edge.r < 100 and edge.g < 100)

    // Facing coverage depends on orientation, independent of the depth of the box.
    scene.decals[0].facing = 0.5
    scene.decals[0].boxToWorld.m[0, 2] = -4
    let front = (expect drawn(gpu, ref renderer, ref scene)).pixelColor(27, 32)
    Swag.require(front.r > 150 and front.b < 100)
    scene.decals[0].boxToWorld.m[0, 2] = 4
    let back = (expect drawn(gpu, ref renderer, ref scene)).pixelColor(27, 32)
    Swag.require(back.b > 150 and back.r < 100)

    // Separate floors share one horizontal footprint. Two boxes overlap on
    // the middle floor, where the last paint must win in every occupied cell.
    scene.decals.clear()
    scene.materials.add(Prism.Material{baseColor: {0, 1, 0, 1}, metallic: 0})
    for floor in [-12.0_f32, 0.0_f32, 12.0_f32]
    {
        var layer = box
        layer.m[3, 1] = floor
        scene.decals.add(Prism.Decal{boxToWorld: layer, material: 2})
    }

    // Paint order crosses a packed reference row in the middle projector stack.
    for _ in 5
    {
        scene.decals.add(Prism.Decal{boxToWorld: box, material: 1})
    }

    let upper = (expect drawn(gpu, ref renderer, ref scene)).pixelColor(27, 27)
    Swag.require(upper.r > 150 and upper.g < 100 and upper.b < 100)
    scene.decals.add(Prism.Decal{boxToWorld: box, material: 2})
    let lower = (expect drawn(gpu, ref renderer, ref scene)).pixelColor(27, 37)
    Swag.require(lower.g > 150 and lower.r < 100 and lower.b < 100)

    // Fully transparent paint must leave the preceding layer intact.
    scene.materials[2].baseColor.w = 0
    let through = (expect drawn(gpu, ref renderer, ref scene)).pixelColor(27, 37)
    Swag.require(through.r > 150 and through.g < 100 and through.b < 100)
}

// Under a uniform white environment, a white surface reflects as much light as it receives:
// a dielectric exactly, since its diffuse and specular lobes split the same radiance, and a
// smooth metal up to the energy single scattering loses. Both match an unlit white surface,
// which shows the environment's radiance unchanged.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device

    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    renderer.settings.solarSky.enabled = false
    renderer.settings.toneMapper       = .Clamp
    renderer.settings.exposure         = {0.5}
    expect renderer.setEnvironment(whiteFurnace(), {cubeSize: 32, specularSize: 32, specularLowestSize: 4, specularSamples: 256,
                                                    irradianceSize: 16, sheenSize: 16, sheenSamples: 16})

    var unlit     = square(Prism.Material{unlit: true})
    let white     = expect drawn(gpu, ref renderer, ref unlit)
    let reference = white.pixelColor(32, 32)
    Swag.require(reference.r > 150 and
                 reference.r < 230 and
                 reference.r == reference.g and
                 reference.g == reference.b)

    var dielectric = square(Prism.Material{metallic: 0, roughness: 0.5})
    let diffuse    = expect drawn(gpu, ref renderer, ref dielectric)
    Swag.require(channelDistance(diffuse.pixelColor(32, 32), reference) <= 3)

    var metal    = square(Prism.Material{metallic: 1, roughness: 0.2})
    let specular = expect drawn(gpu, ref renderer, ref metal)
    let shiny    = specular.pixelColor(32, 32)
    Swag.require(channelDistance(shiny, reference) <= 10 and shiny.r <= reference.r + 2)

    // Multiple scattering must return the lost energy even for a rough metal.
    metal.materials[0].roughness = 1
    let rough = expect drawn(gpu, ref renderer, ref metal)
    Swag.require(channelDistance(rough.pixelColor(32, 32), reference) <= 3)

    // A mirror tilted by a normal map still reflects the white environment at
    // 30 degrees. At 75 degrees its reflection points back into the surface.
    var mapped = square(Prism.Material{metallic: 1, roughness: 0.1})
    for _ in 4
    {
        mapped.meshes[0].primitives[0].tangents.add({1, 0, 0, 1})
    }

    mapped.images.add(Pixel.Image.create(1, 1, .RGBA8))
    mapped.textures.add(Prism.Texture{image: 0})
    mapped.materials[0].setTexture(.Normal, {texture: 0})
    mapped.images[0].fill(Pixel.Color.fromRgb(191, 128, 238))
    let visible = (expect drawn(gpu, ref renderer, ref mapped)).pixelColor(32, 32)
    mapped.images[0].fill(Pixel.Color.fromRgb(251, 128, 161))
    let hidden = (expect drawn(gpu, ref renderer, ref mapped)).pixelColor(32, 32)
    Console.printf("mapped mirror: % above the surface, % below\n", visible.r, hidden.r)
    Swag.require(channelDistance(visible, reference) <= 5, "a visible mapped reflection keeps the environment light")
    Swag.require(hidden.r < visible.r / 3, "a reflection beneath the surface still sees the sky")

    if ScreenSpaceLighting.supports(gpu.features())
    {
        renderer.settings.screenSpace.reflections.enabled = false
        let smooth: [2] f32 = [0, 0.05]
        for roughness in smooth
        {
            metal.materials[0].roughness = roughness
            let mirror = (expect drawn(gpu, ref renderer, ref metal)).pixelColor(32, 32)
            renderer.settings.screenSpace.enabled = true
            let occlusion = (expect drawn(gpu, ref renderer, ref metal)).pixelColor(32, 32)
            Console.printf("open mirror at roughness %: % before GTAO, % with GTAO\n", roughness, mirror.r, occlusion.r)
            Swag.require(channelDistance(mirror, reference) <= 3)
            Swag.require(channelDistance(occlusion, mirror) <= 3, "an unoccluded mirror keeps its reflection")
        }
    }
}

// A masked surface is cut out where its alpha is below the cutoff and fully opaque elsewhere,
// with alpha to coverage under multisampling as with the cutoff test without it.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device

    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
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

        // A separate linear map contributes to the same coverage test in shading and depth.
        var mapped = square(Prism.Material{unlit: true, alphaMode: .Mask, alphaCutoff: 0.5})
        addRedGreenTexture(ref mapped)
        mapped.materials[0].setTexture(.Opacity, {texture: 0})
        let coverage = expect drawn(gpu, ref renderer, ref mapped)
        Swag.require(channelDistance(coverage.pixelColor(22, 32), reference) <= 1)
        Swag.require(coverage.pixelColor(42, 32).argb == Pixel.Argb.Black)
    }
}

// Half-covered white over opaque black yields 0.5 in linear light. The output
// encodes that linear value for the display.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device

    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    renderer.settings.toneMapper = .Clamp

    var blended = square(Prism.Material{baseColor: {1, 1, 1, 0.5}, unlit: true, alphaMode: .Blend})
    let half    = (expect drawn(gpu, ref renderer, ref blended)).pixelColor(32, 32)

    var opaque = square(Prism.Material{unlit: true})
    let whole  = (expect drawn(gpu, ref renderer, ref opaque)).pixelColor(32, 32)
    let expected = Pixel.Color.fromLinear({0.5, 0.5, 0.5, 1})
    Swag.require(whole.r == 255 and half.a == 255 and channelDistance(half, expected) <= 2)
}

// A texture transform and a second coordinate set both move where texels land: an offset of
// half the image swaps the two texels, and so does reading the mirrored set.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device

    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    renderer.settings.toneMapper = .Clamp

    var scene = square(Prism.Material{unlit: true})
    addRedGreenTexture(ref scene)
    scene.materials[0].setTexture(.BaseColor, {texture: 0})
    let plain = expect drawn(gpu, ref renderer, ref scene)
    let left  = plain.pixelColor(22, 32)
    let right = plain.pixelColor(42, 32)
    Swag.require(left.r > 200 and left.g < 40 and right.g > 200 and right.r < 40 or left.g > 200 and left.r < 40 and right.r > 200 and right.g < 40)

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
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device

    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    renderer.settings.toneMapper = .Clamp

    var scene = square(Prism.Material{baseColor: {1, 1, 0, 1}, unlit: true})
    for _ in 4
    {
        scene.meshes[0].primitives[0].colors.add({0, 1, 1, 1})
    }

    let color = (expect drawn(gpu, ref renderer, ref scene)).pixelColor(32, 32)
    Swag.require(color.r < 8 and color.g > 240 and color.b < 8)
}

// Builds a square folded along its vertical middle, the left half facing up and to the left and
// the right half up and to the right. `flat` gives each half its own vertices and the normal of
// its face; otherwise the halves share the fold and have no normals.
func fold(flat: bool)->Prism.Scene
{
    var result:    #returntype
    var primitive: Prism.Primitive
    let left:      [4] Vector3 = [{-1, -1, -0.5}, {0, -1, 0.5}, {0, 1, 0.5}, {-1, 1, -0.5}]
    let right:     [4] Vector3 = [{0, -1, 0.5}, {1, -1, -0.5}, {1, 1, -0.5}, {0, 1, 0.5}]
    if flat
    {
        primitive.positions.add(left)
        primitive.positions.add(right)
        for _ in 4
        {
            primitive.normals.add(Vector3{-1, 0, 1}.normalized())
        }

        for _ in 4
        {
            primitive.normals.add(Vector3{1, 0, 1}.normalized())
        }

        let indices: [12] u32 = [0, 1, 2, 0, 2, 3, 4, 5, 6, 4, 6, 7]
        primitive.indices.add(indices)
    }
    else
    {
        let shared: [6] Vector3 = [{-1, -1, -0.5}, {0, -1, 0.5}, {0, 1, 0.5}, {-1, 1, -0.5}, {1, -1, -0.5}, {1, 1, -0.5}]
        primitive.positions.add(shared)
        let indices: [12] u32 = [0, 1, 2, 0, 2, 3, 1, 4, 5, 1, 5, 2]
        primitive.indices.add(indices)
    }

    primitive.material = 0
    var mesh: Prism.Mesh
    mesh.primitives.add(#move primitive)
    result.meshes.add(#move mesh)
    result.materials.add(Prism.Material{metallic: 0, roughness: 0.6})
    result.nodes.add(Prism.Node{mesh: 0})
    result.roots.add(0)
    return result
}

// A primitive without normals is shaded flat, as glTF requires: the folded square without
// normals shows what its two halves show with the normal of each face, and not the normal that
// shared vertices would blend across the fold. The headlight, from above and to the left, lights
// the halves differently; the solar sky is off, since its noon sun would light them alike.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device

    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    renderer.settings.solarSky.enabled = false
    renderer.settings.headlight        = 0.5

    var faces            = fold(true)
    var computed         = fold(false)
    let expected         = expect drawn(gpu, ref renderer, ref faces)
    let shaded           = expect drawn(gpu, ref renderer, ref computed)
    let samples: [4] s32 = [20, 26, 38, 44]
    for x in samples
    {
        Swag.require(channelDistance(shaded.pixelColor(x, 32), expected.pixelColor(x, 32)) <= 2)
    }

    Swag.require(channelDistance(expected.pixelColor(20, 32), expected.pixelColor(44, 32)) > 8)
}

// A tangent-space normal leaning along the bitangent must keep its lighting
// when the instance is mirrored along the tangent, for either UV orientation.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    renderer.settings.headlight            = 2
    renderer.settings.environmentIntensity = 0
    renderer.settings.solarSky.enabled     = false
    renderer.settings.toneMapper           = .Clamp

    var colors: [2] Pixel.Color
    for i in 2
    {
        var scene = square(Prism.Material{metallic: 0, roughness: 0.7})
        let sign  = i == 0 ? 1.0_f32 : -1.0_f32
        for _ in 4
        {
            scene.meshes[0].primitives[0].tangents.add({1, 0, 0, sign})
        }

        let texel: [4] u8 = [128, 218, 218, 255]
        scene.images.add(Pixel.Image.create(1, 1, .RGBA8, texel))
        scene.textures.add(Prism.Texture{image: 0})
        scene.materials[0].setTexture(.Normal, {texture: 0})
        colors[i] = (expect drawn(gpu, ref renderer, ref scene)).pixelColor(32, 32)
        scene.nodes[0].scale = {-1, 1, 1}
        let mirrored = (expect drawn(gpu, ref renderer, ref scene)).pixelColor(31, 32)
        Swag.require(channelDistance(colors[i], mirrored) <= 3)
    }

    Swag.require(colors[0].r > colors[1].r + 50)
}

// A brushed metal lit along its specular lobe must look the same with a
// constant normal map as with the equivalent tilted vertex frame.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    renderer.settings.headlight            = 0.2
    renderer.settings.environmentIntensity = 0
    renderer.settings.solarSky.enabled     = false
    renderer.settings.toneMapper           = .Clamp

    let material      = Prism.Material{metallic: 1, roughness: 0.35, anisotropy: {strength: 0.7}}
    let texel: [4] u8 = [99, 177, 242, 255]
    var mapped        = square(material)
    mapped.images.add(Pixel.Image.create(1, 1, .RGBA8, texel))
    mapped.textures.add(Prism.Texture{image: 0})
    mapped.materials[0].setTexture(.Normal, {texture: 0})

    var tilted = square(material)
    let n      = Vector3{-57, 99, 229}.normalized()
    let t      = Vector3{1, 0, 0} - Vector3{n.x, n.y, 1 + n.z} * (n.x / (1 + n.z))
    for i in 4
    {
        mapped.meshes[0].primitives[0].tangents.add({1, 0, 0, 1})
        tilted.meshes[0].primitives[0].normals[i] = n
        tilted.meshes[0].primitives[0].tangents.add({t.x, t.y, t.z, 1})
    }

    let reference = expect drawn(gpu, ref renderer, ref tilted)
    let image     = expect drawn(gpu, ref renderer, ref mapped)
    Swag.require(reference.pixelColor(32, 32).r > 60)
    for x in 16 until 48
    {
        Swag.require(channelDistance(image.pixelColor(x, 32), reference.pixelColor(x, 32)) <= 3)
    }
}

// BC5 stores only the XY components of a normal. Its RGB equivalent must give the same
// lighting, whether the GPU reads the blocks or the renderer uploads their decoded pixels.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    renderer.settings.headlight            = 1
    renderer.settings.environmentIntensity = 0
    renderer.settings.solarSky.enabled     = false
    renderer.settings.toneMapper           = .Clamp

    var scene = square(Prism.Material{baseColor: {0.15, 0.3, 0.7, 1}, metallic: 0, roughness: 0.7})
    scene.textures.add(Prism.Texture{image: 0})
    scene.materials[0].setTexture(.Normal, {texture: 0})
    scene.images.add(Pixel.Image.create(4, 4, .RGBA8))
    scene.images[0].fill(Pixel.Color.fromRgb(179, 128, 244))
    let reference = (expect drawn(gpu, ref renderer, ref scene)).pixelColor(32, 32)
    Swag.require(reference.b > 80 and reference.b > reference.r + 40)

    scene.images[0].fill(Pixel.Color.fromRgb(179, 128, 0))
    let decoded = (expect drawn(gpu, ref renderer, ref scene)).pixelColor(32, 32)
    Swag.require(channelDistance(decoded, reference) <= 2)

    let xy: [16] u8 = [179, 179, 0, 0, 0, 0, 0, 0, 128, 128, 0, 0, 0, 0, 0, 0]
    var normal      = Prism.CompressedImage{format: .Bc5, width: 4, height: 4, levels: 1}
    normal.blocks.add(xy)
    scene.compressedImages.add(#move normal)
    let compressed = (expect drawn(gpu, ref renderer, ref scene)).pixelColor(32, 32)
    Swag.require(channelDistance(compressed, reference) <= 2)
}

// With no incident light the coat reflects nothing and transmits 96% of the
// emission at normal incidence. The iridescent base cannot create extra light.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    renderer.settings.environmentIntensity = 0
    renderer.settings.solarSky.enabled     = false
    renderer.settings.toneMapper           = .Clamp
    var plain     = square(Prism.Material{unlit: true, baseColor: {0.48, 0.24, 0.12, 1}})
    let reference = (expect drawn(gpu, ref renderer, ref plain)).pixelColor(32, 32)
    var coated    = square(Prism.Material{metallic: 0.5, roughness: 0.4, emissive: {0.5, 0.25, 0.125},
                                          clearcoat: {factor: 1}, iridescence: {factor: 1}})
    let actual = (expect drawn(gpu, ref renderer, ref coated)).pixelColor(32, 32)
    Swag.require(reference.r > 100 and channelDistance(actual, reference) <= 1)
}

// Only the coat reflects a uniform environment over the black base at normal incidence.
// A rougher base must leave the coat unchanged, while removing the authored occlusion brightens it.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: Prism.IDevice = device
    var renderer = expect Prism.Renderer.create(gpu, {quality: .Reference})
    renderer.settings.solarSky.enabled = false
    renderer.settings.toneMapper       = .Clamp
    renderer.settings.exposure         = {5}
    expect renderer.setEnvironment(whiteFurnace(), {cubeSize: 16, specularSize: 16, specularLowestSize: 4, specularSamples: 32,
                                                    irradianceSize: 8, sheenSize: 8, sheenSamples: 16})

    var scene = square(Prism.Material{baseColor: {0, 0, 0, 1}, metallic: 1, roughness: 0.1,
                                      clearcoat: {factor: 1, roughness: 0.12}})
    let pixels: [4] u8 = [96, 255, 255, 255]
    scene.images.add(Pixel.Image.create(1, 1, .RGBA8, pixels))
    scene.textures.add(Prism.Texture{image: 0})
    scene.materials[0].setTexture(.Occlusion, {texture: 0})
    let smooth = (expect drawn(gpu, ref renderer, ref scene)).pixelColor(32, 32)
    scene.materials[0].roughness = 0.85
    let rough = (expect drawn(gpu, ref renderer, ref scene)).pixelColor(32, 32)
    Swag.check(channelDistance(smooth, rough) <= 2, Format.toString("base roughness shifted the coat from % to %", smooth, rough))

    scene.materials[0].clearcoat.roughness = 0.85
    let broad = (expect drawn(gpu, ref renderer, ref scene)).pixelColor(32, 32)
    Swag.check(broad.r + 4 < rough.r, "the occluded coat follows its own roughness")

    scene.images[0].fill(Pixel.Color.fromRgb(255, 255, 255))
    let open = (expect drawn(gpu, ref renderer, ref scene)).pixelColor(32, 32)
    Swag.check(rough.r > 30 and open.r > rough.r + 12, "the coat still honors the authored occlusion")
}

// Read the normal of a secondary hit from the software traversal and
// from the frame's selected traversal. UV1 mirrors the mask of UV0.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not TracedReflections.supports(gpu.features()) or not RayScene.isSupported(gpu)
    {
        reportSkippedCase()
        return
    }

    let stage = #run stageOver("traceNormals", [SwagCommon, SwagScreenSpace, RayScene.SwagRays, RayScene.SwagSurface], """
        struct NormalPush
        {
            scene:  TraceScene
            tables: U32x4
            params: U32x4
        }

        #[Swag.Shader.Compute(4)]
        func traceNormals(push: NormalPush)
        {
            let lane = Swag.Shader.localInvocationId().x
            let origin:    F32x3 = [(lane & 1) == 0 ? -0.5_f32 : 0.5, 0.2, 1]
            let direction: F32x3 = [0, 0, -1]
            var frame    = Tracer!{TraceMode.Top}{scene: push.scene}
            var software = Tracer!{TraceMode.None}{scene: push.scene}
            let hit      = lane < 2 ? frame.closest(origin, direction, 2) : software.closest(origin, direction, 2)
            let value    = hit.isFound() ? withAlpha(push.scene.surface!{.None}(hit, direction).normal, 1) : splat4(0)
            Swag.Shader.store(imageAt!{.Rgba32F}(push.tables.x), [cast(s32, lane), 0], value)
        }

        """)
    let pipeline = expect gpu.createComputePipeline({shaders: {compute: stage, name: "test.secondaryNormals"},
                                                     pushConstantBytes: cast(u32, #sizeof(TestTracePush))})
    defer gpu.destroyPipeline(pipeline)
    let output = expect gpu.createTexture({width: 4, height: 1, format: .Rgba32Float, storage: true}, [])
    defer gpu.destroyTexture(output)
    let destination = expect gpu.createStorageTextureDescriptor(output, 0)
    defer gpu.destroyDescriptor(destination)
    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    renderer.settings.screenSpace.enabled       = true
    renderer.settings.tracedReflections.enabled = true

    for orientation in 2
    {
        let sign  = orientation == 0 ? 1.0_f32 : -1.0_f32
        var scene = square(Material{alphaMode: .Mask, doubleSided: true})
        for _ in 4
        {
            scene.meshes[0].primitives[0].tangents.add({1, 0, 0, sign})
        }

        let normal: [4] u8 = [128, 218, 218, 255]
        let mask:   [8] u8 = [255, 255, 255, 255, 255, 255, 255, 0]
        scene.images.add(Pixel.Image.create(1, 1, .RGBA8, normal))
        scene.images.add(Pixel.Image.create(2, 1, .RGBA8, mask))
        scene.textures.add(Texture{image: 0})
        scene.textures.add(Texture{image: 1})
        scene.materials[0].setTexture(.Normal, {texture: 0})
        scene.materials[0].setTexture(.BaseColor, {texture: 1, texCoord: 1})
        for mirrored in 2
        {
            scene.nodes[0].scale.x = mirrored == 0 ? 1 : -1
            discard expect drawn(gpu, ref renderer, ref scene)
            let constants = TestTracePush{scene: renderer.rayScene.tables(), tables: [destination.index, 0, 0, 0]}
            var commands: CommandList
            commands.barrier(Barrier.ofTexture(output, .ShaderRead, .ShaderWrite))
            commands.setPipeline(pipeline)
            commands.setPushConstants(constants)
            commands.dispatch(1)
            commands.barrier(Barrier.ofTexture(output, .ShaderWrite, .ShaderRead))
            discard expect submitList(gpu, ref commands)
            let result = expect Prism.readTexture(gpu, {output})
            for path in 2
            {
                let left = cast(s32, path * 2)
                let hit  = texelAt(result, mirrored == 0 ? left + 1 : left, 0)
                let gap  = texelAt(result, mirrored == 0 ? left : left + 1, 0)
                Swag.require(gap.w == 0 and hit.w == 1, "the secondary ray missed the UV1 cutout")
                Swag.require(hit.y * sign > 0.6 and hit.z > 0.6, "mirroring flipped the secondary bitangent")
            }
        }
    }
}

// Evaluate the same receiver on a ray hit and after ReSTIR stores it for spatial reuse.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not TracedReflections.supports(gpu.features()) or not RayScene.isSupported(gpu)
    {
        reportSkippedCase()
        return
    }

    let restir = #run swagFile("restir.swg", #include("../../../src/renderer/raytracing/shaders/restir.swg"))
    let stage  = #run stageOver("compareLobes", [SwagCommon, SwagScreenSpace, RayScene.SwagRays, RayScene.SwagSurface, RayScene.SwagLights, restir], """
        // The first pass keeps the lobes of the hit and stores its surface, whose lobes the second one reads.
        #[Swag.Shader.Compute(4)]
        func compareLobes(push: EmissivePush)
        {
            let lane = Swag.Shader.localInvocationId().x
            let ray: F32x3 = [0, 0, -1]
            var surface: TraceSurface
            if push.params.x == 0
            {
                var tracer = Tracer!{TraceMode.Top}{scene: push.scene}
                let hit    = tracer.closest([0.2, 0.1, 1], ray, 2)
                if not hit.isFound()
                {
                    return
                }

                surface          = push.scene.surface!{.None}(hit, ray)
                surface.specular = lane == 0 ? 0.0_f32 : lane == 1 ? 0.5 : 1
                surface.metallic = lane == 3 ? 0.5_f32 : 0
                push.store(lane, ref surface, true)
            }
            else
            {
                let receiver = push.receiver(push.tables.x, lane)
                if not receiver.isFound
                {
                    return
                }

                surface = push.surface(ref receiver, lane)
            }

            let view  = lane == 3 ? surface.normal : cast(F32x3, [Swag.sqrt(0.96_f32), 0, 0.2])
            let lobes = surface.lobes(view, reflect(-view, surface.normal))
            let at    = lane * 4 + push.params.x * 2
            writableAt!{f32}(push.tables.y)[at]     = lobes.albedo.x
            writableAt!{f32}(push.tables.y)[at + 1] = lobes.specular.x
        }

        """)
    let pipeline = expect gpu.createComputePipeline({shaders: {compute: stage, name: "test.tracedLobes"},
                                                     pushConstantBytes: cast(u32, #sizeof(Shading.EmissivePush))})
    defer gpu.destroyPipeline(pipeline)
    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    renderer.settings.screenSpace.enabled       = true
    renderer.settings.tracedReflections.enabled = true
    var scene = square(Material{baseColor: {1, 1, 1, 1}, roughness: 0.5, ior: 1.5})
    discard expect drawn(gpu, ref renderer, ref scene)
    var surfaces = expect EmissiveBuffer.create(gpu, 64)
    defer surfaces.release(gpu)
    var materials = expect EmissiveBuffer.create(gpu, 64)
    defer materials.release(gpu)
    var output = expect EmissiveBuffer.create(gpu, 64)
    defer output.release(gpu)
    var constants = Shading.EmissivePush{scene: renderer.rayScene.tables(), materials: materials.entry.index}
    constants.tables.x = surfaces.entry.index
    constants.tables.y = output.entry.index
    var commands: CommandList
    commands.barrier(Barrier.ofBuffer(surfaces.buffer, .AnyRead, .ShaderWrite))
    commands.barrier(Barrier.ofBuffer(materials.buffer, .AnyRead, .ShaderWrite))
    commands.barrier(Barrier.ofBuffer(output.buffer, .AnyRead, .ShaderWrite))
    commands.setPipeline(pipeline)
    commands.setPushConstants(constants)
    commands.dispatch(1)
    commands.barrier(Barrier.ofBuffer(surfaces.buffer, .ShaderWrite, .AnyRead))
    commands.barrier(Barrier.ofBuffer(materials.buffer, .ShaderWrite, .AnyRead))
    commands.barrier(Barrier.ofBuffer(output.buffer, .ShaderWrite, .ShaderWrite))
    constants.params.x = 1
    commands.setPushConstants(constants)
    commands.dispatch(1)
    commands.barrier(Barrier.ofBuffer(output.buffer, .ShaderWrite, .AnyRead))
    discard expect submitList(gpu, ref commands)

    let result = readFloats(gpu, output.buffer, 0, 16)

    // Each row holds diffuse and specular, then the same pair from storage.
    // At N.V = 0.2, Schlick gives 0.04 + 0.96 * 0.8^5 for the full dielectric.
    // At normal incidence the half-metal retains half of 1 - 0.04 as diffuse.
    for offset in [0, 2]
    {
        Swag.require(result[offset] == 1 and result[offset + 1] == 0)
        Swag.require(Math.abs(result[offset + 8] - 0.6454272) < 0.0001)
        Swag.require(result[offset + 9] > 0 and Math.abs(result[offset + 5] / result[offset + 9] - 0.5) < 0.001)
        Swag.require(Math.abs(result[offset + 12] - 0.48) < 0.001)
    }
}
