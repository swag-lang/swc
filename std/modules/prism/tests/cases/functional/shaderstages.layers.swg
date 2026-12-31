#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// The layers of a surface that hides what is behind it: a coat, a cloth, a film, fibers, and light through a sheet.
#test
{
    let device = openStageDevice()
    defer CpuDevice.close(device)
    var renderer = expect createLightingRenderer(device)
    var trial    = LightTrial{device, ref renderer}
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
        discard trial.render(ref scene, settings)
    }

    // The coat and the cloth read the probes for lobes of their own.
    settings.globalIllumination.enabled = true
    discard trial.render(ref scene, settings)
}

// The surfaces that let light through: panes, blended surfaces and both, then their fog, the passes that trace for them, and the pages
// that they ask for.
#test
{
    let device = openStageDevice()
    defer CpuDevice.close(device)
    var renderer = expect createLightingRenderer(device)
    var trial    = LightTrial{device, ref renderer}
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
        discard trial.render(ref scene, settings)
    }

    // A close receiver stops the projected ray before it travels the full thickness of the lens.
    scene.materials[1] = list[1]
    let fixed = trial.render(ref scene, settings)
    scene.materials[1].volume.refractionPlane = true
    let planar = trial.render(ref scene, settings)
    Swag.require(differ(ref fixed, ref planar))
    scene.materials[1] = list.back()

    // The fog, near and past the end of its volume.
    settings.volumetricFog.enabled     = true
    settings.volumetricFog.density     = 0.08
    settings.volumetricFog.maxDistance = 4
    discard trial.render(ref scene, settings)
    settings.volumetricFog.enabled = false

    // A blended sheet in front of the sphere: the samples of the pixel wait in its layers.
    var sheet = primitiveOf(2)
    addQuad(ref sheet, {-1, 0, 1.2}, {2, 0, 0}, {0, 1.4, 0})
    scene.meshes[0].primitives.add(#move sheet)
    scene.materials.add(Material{baseColor: {0.9, 0.5, 0.3, 0.4}, metallic: 0, roughness: 0.4, alphaMode: .Blend, doubleSided: true})
    for i in [1, 4, 6]
    {
        scene.materials[1] = list[i]
        discard trial.render(ref scene, settings)
    }

    // The rays that the panes and the blended surfaces share on a small grid, then the pages that they ask for.
    settings.globalIllumination.enabled = true
    settings.screenSpace.enabled        = true
    settings.tracedReflections.enabled  = true
    for i in [2, 5]
    {
        scene.materials[1] = list[i]
        discard trial.render(ref scene, settings)
    }

    settings.shadows.virtual.enabled = true
    scene.materials[1] = list[0]
    discard trial.render(ref scene, settings)
}

// Only the diffuse receiver bends and concentrates the incident light through the authored cap.
#test
{
    let device = openStageDevice()
    defer CpuDevice.close(device)
    var renderer = expect createLightingRenderer(device)
    var trial    = LightTrial{device, ref renderer}
    let settings = openSettings()

    var scene = layeredScene()
    var receiver = primitiveOf(1)
    addQuad(ref receiver, {-0.8, -0.8, 0}, {1.6, 0, 0}, {0, 1.6, 0})
    scene.meshes[0].primitives[1] = #move receiver
    let iris = ref scene.materials[1]
    iris.specular.factor = 0
    iris.ior = 1.376

    let exposed = trial.render(ref scene, settings)
    iris.iris = {corneaRadius: 1.5, corneaCenterZ: -0.4, apertureRadius: 1.0, caustic: 0}
    let refracted = trial.render(ref scene, settings)
    Swag.require(differ(ref exposed, ref refracted))

    iris.iris.caustic = 1
    let focused = trial.render(ref scene, settings)
    Swag.require(differ(ref refracted, ref focused))
}
