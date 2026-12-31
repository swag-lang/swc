#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Authored in Blender 5.3 with 2 by 2 packed images, pixels given here from the top row.

private func materialNamed(scene: *const Scene, name: string)->*const Material
    where result from scene
{
    for ref material in scene.materials where material.name == name
    {
        return material
    }

    Swag.require(false, name)
    return ref scene.materials[0]
}

private func imageOf(scene: *const Scene, material: *const Material, slot: TextureSlot)->*const Pixel.Image
    where result from scene
{
    let reference = material.texture(slot)
    Swag.require(reference.isPresent())
    return ref scene.images[scene.textures[reference.texture].image]
}

private func requireValues(image: *const Pixel.Image, channel: u32, values: [..] const u8)
{
    Swag.require(image.width == 2 and image.height == 2)
    for value, index in values
    {
        let color = image.pixelColor(cast(s32, index % 2), cast(s32, index / 2))
        let actual = channel == 0 ? color.r : channel == 1 ? color.g : channel == 2 ? color.b : color.a
        Swag.require(actual == value)
    }
}

// A UV map by name through a point Mapping node, closest mirrored sampling, and roughness and
// metalness read from the channels of one data image through Separate Color.
#test
{
    let scene    = expect Scene.load(testFixturePath("textures-5.3.blend"))
    let material = materialNamed(ref scene, "Mapped")
    let base     = material.texture(.BaseColor)
    let sampler  = scene.samplers[scene.textures[base.texture].sampler]
    Swag.require(base.texCoord == 1 and sampler.magFilter == .Nearest and sampler.minFilter == .Nearest)
    Swag.require(sampler.wrapS == .MirroredRepeat and sampler.wrapT == .MirroredRepeat)

    // Blender scales, turns and moves its coordinates, whose V runs up.
    let cosine = Math.cos(0.5_f32)
    let sine   = Math.sin(0.5_f32)
    let points: [3] Vector2 = [{0, 0}, {1, 0.25}, {0.5, 1}]
    for point in points
    {
        let u = point.x
        let v = 1 - point.y
        let turned = Vector2{cosine * 1.7 * u - sine * 0.6 * v + 0.13,
                             1 - (sine * 1.7 * u + cosine * 0.6 * v + 0.29)}
        Swag.require(base.transform.apply(point).isEqualEpsilon(turned, 1e-5))
    }

    Swag.require(material.roughness == 1 and material.metallic == 1)
    let packed = imageOf(ref scene, material, .MetallicRoughness)
    requireValues(packed, 1, [10, 60, 110, 160])
    requireValues(packed, 2, [200, 150, 100, 50])
}

// A gray roughness beside a constant metalness is repacked, a normal map tagged sRGB is read
// decoded as Blender reads it, and alpha from another image drives the opacity.
#test
{
    let scene    = expect Scene.load(testFixturePath("textures-5.3.blend"))
    let material = materialNamed(ref scene, "Repacked")
    Swag.require(material.roughness == 1 and material.metallic == 0.5 and material.alphaMode == .Blend)

    let packed = imageOf(ref scene, material, .MetallicRoughness)
    requireValues(packed, 1, [20, 80, 140, 200])
    requireValues(packed, 2, [255, 255, 255, 255])
    let sampler = scene.samplers[scene.textures[material.texture(.MetallicRoughness).texture].sampler]
    Swag.require(sampler.wrapS == .ClampToEdge and sampler.wrapT == .ClampToEdge)

    let normal = imageOf(ref scene, material, .Normal)
    requireValues(normal, 0, [55, 128, 55, 55])
    requireValues(normal, 1, [55, 55, 128, 55])
    requireValues(normal, 2, [255, 255, 255, 255])
    requireValues(imageOf(ref scene, material, .Opacity), 0, [255, 128, 64, 0])
}

// What no image reads directly keeps the socket value, and the notice names the input.
#test
{
    let scene    = expect Scene.load(testFixturePath("textures-5.3.blend"))
    let material = materialNamed(ref scene, "Procedural")
    Swag.require(material.roughness == 0.25 and material.metallic == 0)
    Swag.require(not material.texture(.MetallicRoughness).isPresent() and not material.texture(.Emissive).isPresent())
    let base = material.texture(.BaseColor)
    Swag.require(scene.samplers[scene.textures[base.texture].sampler].wrapS == .ClampToEdge)

    for expected in ["Blender linked Roughness input", "Blender linked Metallic input",
                     "Blender linked Emission Color input", "Blender clipped image textures (the edge texels extend)",
                     "Blender generated images that are not packed",
                     "Blender texture mappings other than constant 2D point or vector transforms"]
    {
        var found = false
        for note in scene.ignoredExtensions
        {
            found = found or deref note == expected
        }

        Swag.require(found, expected)
    }

    Swag.require(scene.ignoredExtensions.count == 6)
}
