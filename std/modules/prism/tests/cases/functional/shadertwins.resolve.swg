#global private

using Core, Core.Math

// The resolve of the visibility buffer, which rebuilds the surface of each pixel from its triangle.
//
// The place of a pixel in a sliver depends on the last bits of its corners, which the two languages round apart.
#test
{
    let first  = openTwin(.Glsl)
    let second = openTwin(.Swag)
    defer CpuDevice.close(first)
    defer CpuDevice.close(second)
    var glsl     = expect createLightingRenderer(first)
    var swag     = expect createLightingRenderer(second)
    var twins    = LightTwins{[first, second], [ref glsl, ref swag]}
    var settings = lightingSettings()
    settings.environmentIntensity = 1
    settings.visibilityBuffer     = true

    // The triangle, then its maps, whose levels follow the gradients of the triangle, and the normals beside the pixel.
    var scene = layeredScene()
    twins.compare(ref scene, settings, strays: 20, peak: 10)
    var mapped = bodyOf()
    mapped.normalScale = 0.5
    readMaps(ref mapped, [.BaseColor, .MetallicRoughness, .Normal, .Occlusion])
    scene.materials[0] = mapped
    scene.materials[1] = mapped
    twins.compare(ref scene, settings, strays: 20, peak: 10)

    // A label that the scene projects on both.
    var label = bodyOf(0.2)
    readMaps(ref label, [.BaseColor, .Normal])
    scene.materials.add(label)
    scene.decals.add({boxToWorld: Matrix4x4.createTranslation({0.3, 0.4, 0.5}), material: 2})
    twins.compare(ref scene, settings, strays: 20, peak: 10)

    // The normals of the G-buffer, and the triangles that a compute shader rasterizes.
    settings.screenSpace.enabled = true
    twins.compare(ref scene, settings, strays: 20, peak: 10)
    settings.screenSpace.enabled = false
    settings.softwareRaster      = true
    twins.compare(ref scene, settings, strays: 20, peak: 10)

    // A coat with its own normals, on fibers and a mask.
    var coat = mapped
    coat.clearcoat   = {factor: 0.8, roughness: 0.15}
    coat.anisotropy  = {strength: 0.8, rotation: Angle.fromDegrees(30)}
    coat.alphaMode   = .Mask
    coat.alphaCutoff = 0.7
    readMaps(ref coat, [.ClearcoatNormal, .ClearcoatRoughness])
    scene.materials[0] = coat
    scene.materials[1] = coat
    twins.compare(ref scene, settings, strays: 20, peak: 10)

    // Another set of coordinates, turned, the colors of the vertices, and flat faces that both sides show.
    var plain = mapped
    plain.doubleSided = true
    plain.setTexture(.BaseColor, {texture: 0, texCoord: 1, transform: {rotation: Angle.fromDegrees(20), scale: {1.5, 0.8}}})
    scene.materials[0] = plain
    scene.materials[1] = plain
    for ref primitive in scene.meshes[0].primitives
    {
        var turned: Array!{Vector2}
        for place, i in primitive.positions
        {
            turned.add({place.y + place.z, place.x})
            primitive.colors.add({0.5 + cast(f32, i % 3) * 0.2, 1, 0.8, 1})
        }

        primitive.texCoordSets.add(#move turned)
        primitive.normals.clear()
    }

    twins.compare(ref scene, settings, strays: 20, peak: 10)
    settings.shadows.enabled = false
    settings.globalIllumination.enabled = true
    twins.compare(ref scene, settings, strays: 20, peak: 10)
}
