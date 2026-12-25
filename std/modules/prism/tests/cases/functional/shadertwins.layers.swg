#global private

using Core, Core.Math

// Returns the ground and the sphere of the lighting tests, with a map whose colors change, under a sun, a lamp and a spot.
func layeredScene()->Scene
{
    let sun    = Light{kind: .Directional, intensity: 2, color: {1, 0.95, 0.85}}
    let lamp   = Light{kind: .Point, intensity: 14, color: {1, 0.8, 0.6}, radius: 0.1}
    let spot   = Light{kind: .Spot, intensity: 40, color: {0.6, 0.8, 1}, innerConeAngle: Angle.fromDegrees(20), outerConeAngle: Angle.fromDegrees(35)}
    var result = lightingScene([sun, lamp, spot], [lightAt({-2, 3, 2}, {0, 0, 0}), Matrix4x4.createTranslation({1.4, 2, 1}), lightAt({-1.5, 2.5, -1}, {0, 0.2, 0})])
    var texels: [16 * 16] [4] u8
    for y in 16
    {
        for x in 16
        {
            texels[y * 16 + x] = [cast(u8, 255 - x * 9), cast(u8, 100 + y * 10), 200, cast(u8, 120 + (x + y) * 4)]
        }
    }

    result.images.add(Pixel.Image.create(16, 16, .RGBA8, Swag.makeSlice(cast(*const u8, ref texels), #sizeof(texels))))
    result.samplers.add(Sampler{wrapS: .MirroredRepeat})
    result.textures.add(Texture{image: 0, sampler: 0})
    for ref primitive in result.meshes[0].primitives
    {
        var coordinates: Array!{Vector2}
        for place in primitive.positions
        {
            coordinates.add({place.x * 0.7 + place.y * 0.3, place.z * 0.7 - place.y * 0.4})
        }

        primitive.texCoordSets.add(#move coordinates)
    }

    return result
}

// Returns a rough gray that is no metal, for the layers over it.
func bodyOf(roughness: f32 = 0.4)->Material => Material{baseColor: {0.8, 0.6, 0.5, 1}, metallic: 0, roughness: roughness}

func readMaps(material: *Material, slots: [..] const TextureSlot)
{
    for slot in slots
    {
        material.setTexture(slot, {texture: 0})
    }
}

// The layers of a surface that hides what is behind it: a coat, a cloth, a film, fibers, and light through a sheet.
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

    var list: Array!{Material}
    var coat = bodyOf()
    coat.clearcoat = {factor: 0.8, roughness: 0.15}
    list.add(coat)
    readMaps(ref coat, [.Clearcoat, .ClearcoatRoughness, .ClearcoatNormal, .Normal])
    list.add(coat)
    var cloth = bodyOf(0.8)
    cloth.sheen = {color: {0.4, 0.5, 0.9}, roughness: 0.4}
    list.add(cloth)
    readMaps(ref cloth, [.SheenColor, .SheenRoughness])
    list.add(cloth)
    var film = bodyOf(0.2)
    film.iridescence = {factor: 0.9, ior: 1.4}
    list.add(film)
    film.metallic = 0.8
    readMaps(ref film, [.Iridescence, .IridescenceThickness])
    list.add(film)
    var brushed = bodyOf(0.35)
    brushed.metallic   = 1
    brushed.anisotropy = {strength: 0.8, rotation: Angle.fromDegrees(30)}
    list.add(brushed)
    readMaps(ref brushed, [.Anisotropy, .Normal])
    list.add(brushed)
    var leaf = bodyOf(0.6)
    leaf.doubleSided         = true
    leaf.diffuseTransmission = {factor: 0.6, color: {0.5, 0.9, 0.7}}
    list.add(leaf)
    leaf.volume = {thickness: 0.2, attenuationDistance: 0.5, attenuationColor: {0.4, 0.8, 0.9}}
    readMaps(ref leaf, [.DiffuseTransmission, .DiffuseTransmissionColor, .Thickness])
    list.add(leaf)

    // Every layer at once, over a brushed metal.
    var all = brushed
    all.metallic    = 0.5
    all.clearcoat   = {factor: 0.6, roughness: 0.3}
    all.sheen       = {color: {0.3, 0.2, 0.5}, roughness: 0.5}
    all.iridescence = {factor: 0.5}
    list.add(all)

    var scene = layeredScene()
    for ref material in list
    {
        scene.materials[0] = material
        scene.materials[1] = material
        twins.compare(ref scene, settings, strays: 12)
    }

    // The coat and the cloth read the probes for lobes of their own.
    settings.globalIllumination.enabled = true
    twins.compare(ref scene, settings, strays: 12)
}

// The surfaces that let light through: panes, blended surfaces and both, then their fog, the passes that trace for them, and the pages
// that they ask for.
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

    var list: Array!{Material}
    var glass = Material{baseColor: {0.9, 0.95, 0.8, 1}, metallic: 0, roughness: 0.02, transmission: 1}
    list.add(glass)
    glass.roughness = 0.3
    glass.volume    = {thickness: 0.4, attenuationDistance: 0.6, attenuationColor: {0.4, 0.8, 0.9}}
    list.add(glass)
    glass.dispersion = 5
    readMaps(ref glass, [.Transmission, .Thickness])
    list.add(glass)
    glass.alphaMode   = .Mask
    glass.alphaCutoff = 0.7
    readMaps(ref glass, [.BaseColor])
    list.add(glass)
    var smoke = Material{baseColor: {0.5, 0.6, 0.9, 0.5}, metallic: 0, roughness: 0.5, alphaMode: .Blend, doubleSided: true, emissive: {0.05, 0, 0.1}}
    list.add(smoke)
    smoke.metallic  = 1
    smoke.roughness = 0.2
    smoke.clearcoat = {factor: 0.5, roughness: 0.1}
    list.add(smoke)
    smoke.metallic     = 0
    smoke.transmission = 0.6
    list.add(smoke)

    var scene = layeredScene()
    for ref material in list
    {
        scene.materials[1] = material
        twins.compare(ref scene, settings, strays: 12)
    }

    // The fog, near and past the end of its volume.
    settings.volumetricFog.enabled     = true
    settings.volumetricFog.density     = 0.08
    settings.volumetricFog.maxDistance = 4
    twins.compare(ref scene, settings, strays: 12)
    settings.volumetricFog.enabled = false

    // A blended sheet in front of the sphere: the samples of the pixel wait in its layers.
    var sheet = primitiveOf(2)
    addQuad(ref sheet, {-1, 0, 1.2}, {2, 0, 0}, {0, 1.4, 0})
    scene.meshes[0].primitives.add(#move sheet)
    scene.materials.add(Material{baseColor: {0.9, 0.5, 0.3, 0.4}, metallic: 0, roughness: 0.4, alphaMode: .Blend, doubleSided: true})
    for i in [1, 4, 6]
    {
        scene.materials[1] = list[i]
        twins.compare(ref scene, settings, strays: 12)
    }

    // The rays that the panes and the blended surfaces share on a small grid, then the pages that they ask for. The passes that trace
    // them differ by a few levels themselves.
    settings.globalIllumination.enabled = true
    settings.screenSpace.enabled        = true
    settings.tracedReflections.enabled  = true
    for i in [2, 5]
    {
        scene.materials[1] = list[i]
        twins.compare(ref scene, settings, strays: 256, peak: 16)
    }

    settings.shadows.virtual.enabled = true
    scene.materials[1] = list[0]
    twins.compare(ref scene, settings, strays: 256, peak: 16)
}
