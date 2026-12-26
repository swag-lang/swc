#global private

using Core, Core.Math

// The materials of the ground and of the sphere: a rough metal and a varnish with a tint.
func finish(scene: *Prism.Scene)
{
    scene.materials[0] = Material{baseColor: {0.7, 0.5, 0.4, 1}, metallic: 0.7, roughness: 0.35}
    scene.materials[1] = Material{baseColor: {0.8, 0.8, 0.9, 1}, metallic: 0, roughness: 0.2, ior: 1.7, emissive: {0.05, 0, 0.02}}
    scene.materials[1].specular = {factor: 0.7, color: {1, 0.6, 0.8}}
}

#test
{
    let device = openStageDevice()
    defer CpuDevice.close(device)
    var renderer = expect createLightingRenderer(device)
    var trial    = LightTrial{device, ref renderer}

    // The points alone, then every kind of light without a size.
    let lamp  = Light{kind: .Point, intensity: 12, color: {1, 0.7, 0.4}}
    let far   = Light{kind: .Point, intensity: 6, color: {0.4, 0.7, 1}, range: 3.2}
    let lamps = lightingScene([lamp, far], [Matrix4x4.createTranslation({-1.2, 1.8, 1}), Matrix4x4.createTranslation({1.4, 0.9, 0.8})])
    discard trial.render(ref lamps, openSettings())
    var polished = lightingScene([lamp, far, Light{kind: .Directional, intensity: 2, color: {1, 0.95, 0.85}},
                                  Light{kind: .Spot, intensity: 40, color: {0.6, 0.8, 1}, innerConeAngle: Angle.fromDegrees(10), outerConeAngle: Angle.fromDegrees(25)}],
                                 [Matrix4x4.createTranslation({-1.2, 1.8, 1}), Matrix4x4.createTranslation({1.4, 0.9, 0.8}), lightAt({-2, 3, 2}, {0, 0, 0}), lightAt({1.5, 3, 1.5}, {0, 0, 0})])
    finish(ref polished)
    discard trial.render(ref polished, openSettings())

    // Each light that has a size, on diffuse and on polished surfaces.
    let lights = [Light{kind: .Directional, intensity: 3, angularDiameter: Angle.fromDegrees(12)}, Light{kind: .Point, intensity: 12, radius: 0.3},
                  Light{kind: .Tube, intensity: 10, radius: 0.05, length: 1.5}, Light{kind: .Rect, intensity: 20, width: 1.2, height: 0.6},
                  Light{kind: .Disk, intensity: 25, radius: 0.5, twoSided: true}, Light{kind: .Spot, intensity: 40, radius: 0.1, innerConeAngle: Angle.fromDegrees(20), outerConeAngle: Angle.fromDegrees(35)}]
    for light in lights
    {
        var scene = lightingScene([light], [lightAt({1.2, 1.9, 1.5}, {0, 0.2, 0})])
        discard trial.render(ref scene, openSettings())
        finish(ref scene)
        discard trial.render(ref scene, openSettings())
    }

    // The environment and the headlight, then what the passes of the screen find.
    var scene    = lightingScene([Light{kind: .Directional, intensity: 2}], [lightAt({-2, 3, 2}, {0, 0, 0})])
    var settings = openSettings()
    finish(ref scene)
    settings.environmentIntensity = 1
    settings.headlight = 1
    discard trial.render(ref scene, settings)
    settings.screenSpace.enabled             = true
    settings.screenSpace.occlusion.enabled   = false
    settings.screenSpace.reflections.enabled = false
    settings.screenSpace.diffuse.enabled     = false
    settings.contactShadows.enabled          = true
    discard trial.render(ref scene, settings)
    settings.contactShadows.resolution = .Full
    discard trial.render(ref scene, settings)
    settings.screenSpace.occlusion.enabled   = true
    settings.screenSpace.reflections.enabled = true
    settings.screenSpace.diffuse.enabled     = true
    discard trial.render(ref scene, settings)

    // A material without light, beside the volume of the probes.
    scene.materials[1].unlit            = true
    settings.screenSpace.enabled        = false
    settings.globalIllumination.enabled = true
    discard trial.render(ref scene, settings)
}

// The maps of the shadows: cascades, spots and cubes, then the pages around the camera.
#test
{
    let device = openStageDevice()
    defer CpuDevice.close(device)
    var renderer = expect createLightingRenderer(device)
    var trial    = LightTrial{device, ref renderer}
    var settings = lightingSettings()
    let sun      = Light{kind: .Directional, intensity: 2}
    let lamp     = Light{kind: .Point, intensity: 14}
    let spot     = Light{kind: .Spot, intensity: 40, innerConeAngle: Angle.fromDegrees(20), outerConeAngle: Angle.fromDegrees(35)}
    let places   = [lightAt({-2, 3, 2}, {0, 0, 0}), Matrix4x4.createTranslation({1.4, 2, 1}), lightAt({-1.5, 2.5, -1}, {0, 0.2, 0})]
    var scene    = lightingScene([sun, lamp, spot], places)

    // The narrow filter of a local light compares the depth of the receiver under all its texels. On a slope the last one can be as deep,
    // and a rounding decides.
    discard trial.render(ref scene, settings)

    // A wide filter reads each point alone.
    settings.shadows.filterRadius = 2.5
    discard trial.render(ref scene, settings)

    // The lights that have a size, whose shadows get softer away from the sphere.
    settings.shadows.filterRadius = 1
    settings.shadows.softShadows  = true
    let wide  = Light{kind: .Directional, intensity: 2, angularDiameter: Angle.fromDegrees(6)}
    let bulb  = Light{kind: .Point, intensity: 14, radius: 0.12}
    let torch = Light{kind: .Spot, intensity: 40, radius: 0.05, innerConeAngle: Angle.fromDegrees(20), outerConeAngle: Angle.fromDegrees(35)}
    var soft  = lightingScene([wide, bulb, torch], places)
    discard trial.render(ref soft, settings)

    // A sphere of colored glass filters the light that crosses it.
    soft.materials[1].transmission = 1
    soft.materials[1].baseColor    = {0.9, 0.4, 0.2, 1}
    discard trial.render(ref soft, settings)
    settings.shadows.virtual.enabled = true
    discard trial.render(ref soft, settings)
    discard trial.render(ref scene, settings)
}

// Skin and fiber materials measurably change the image.
#test
{
    let device = openStageDevice()
    defer CpuDevice.close(device)
    var renderer = expect createLightingRenderer(device)
    var trial    = LightTrial{device, ref renderer}

    let sun      = Light{kind: .Directional, intensity: 1.8, angularDiameter: Angle.fromDegrees(5)}
    let lamp     = Light{kind: .Point, intensity: 3}
    let panel    = Light{kind: .Rect, intensity: 14, width: 0.6, height: 0.4}
    var scene    = lightingScene([sun, lamp, panel], [lightAt({-2, 2, -1}, {}), Matrix4x4.createTranslation({1.2, 1.0, -0.5}), lightAt({1, 2.5, 2}, {})])
    let material = ref scene.materials[1]
    let sphere   = ref scene.meshes[0].primitives[1]
    for sphere.positions.count
    {
        sphere.tangents.add({0, 1, 0, 1})
    }

    deref material = Material{baseColor: {0.72, 0.42, 0.24, 1}, metallic: 0, roughness: 0.42}
    var settings  = openSettings()
    let reference = trial.render(ref scene, settings)
    material.subsurface = {factor: 0.85, radius: {0.22, 0.07, 0.025}}
    let skin = trial.render(ref scene, settings)
    Swag.require(differ(ref reference, ref skin))

    settings.visibilityBuffer = true
    discard trial.render(ref scene, settings)

    material.subsurface       = {}
    material.fiber            = {enabled: true, cuticleTilt: Angle.fromDegrees(4)}
    settings.visibilityBuffer = false
    let hair = trial.render(ref scene, settings)
    Swag.require(differ(ref reference, ref hair))
    for ref tangent in sphere.tangents
    {
        deref tangent = {1, 0, 0, 1}
    }

    let turned = trial.render(ref scene, settings)
    Swag.require(differ(ref hair, ref turned))

    material.baseColor.w = 0.7
    material.alphaMode   = .Blend
    discard trial.render(ref scene, settings)
}

// A view can add or remove a local light without leaving its sun-only opaque
// pipeline active when that pipeline cannot shade all of the view's lights.
#test
{
    let sun   = Light{kind: .Directional, intensity: 3, angularDiameter: Angle.fromDegrees(0.52)}
    let scene = lightingScene([sun], [lightAt({-2, 3, 2}, {})])
    var world: RenderWorld
    world.extract(ref scene)

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    expect renderer.upload(ref scene)
    renderer.settings = lightingSettings()
    renderer.settings.solarSky.enabled        = false
    renderer.settings.shadows.enabled         = true
    renderer.settings.shadows.virtual.enabled = false
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    let camera = lightingCamera()

    expect renderer.render(ref world, camera, target, {})
    Swag.require(renderer.viewPreparation.opaqueSunOnly)

    let lamp = world.addLight({kind: .Point, intensity: 12}, Matrix4x4.createTranslation({1, 2, 0}))
    expect renderer.render(ref world, camera, target, {})
    Swag.require(not renderer.viewPreparation.opaqueSunOnly)

    world.removeLight(lamp)
    expect renderer.render(ref world, camera, target, {})
    Swag.require(renderer.viewPreparation.opaqueSunOnly)

    renderer.settings.shadows.virtual.enabled = true
    expect renderer.render(ref world, camera, target, {})
    Swag.require(not renderer.viewPreparation.opaqueSunOnly)
}
