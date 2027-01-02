#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

const TracedSize = 96_u32

// A floor, two pillars under a red beam that glows, and a sun of 8 degrees.
func tracedScene(floor: Prism.Material)->Prism.Scene
{
    var result: #returntype
    result.materials.add(floor)
    result.materials.add(Prism.Material{baseColor: {0.7, 0.7, 0.65, 1}, roughness: 0.9})
    result.materials.add(Prism.Material{baseColor: {0.6, 0.05, 0.03, 1}, emissive: {0.6, 0.05, 0.03}, roughness: 0.9})
    let boxes: [4] struct {low: Vector3, high: Vector3, material: u32} = [{{-6, -0.2, -6}, {6, 0, 6}, 0},
                                                                   {{-1.4, 0, -1}, {-0.9, 1.4, -0.5}, 1},
                                                                   {{0.9, 0, -1}, {1.4, 1.4, -0.5}, 1},
                                                                   {{-1.6, 1.4, -1.1}, {1.6, 1.7, -0.4}, 2}]
    for box in boxes
    {
        addBoxNode(ref result, box.low, box.high)
        result.meshes.backPtr().primitives[0].material = box.material
    }

    result.lights.add(Prism.Light{kind: .Directional, intensity: 2, angularDiameter: Angle.fromDegrees(8)})
    var sun = Prism.Node{light: 0, hasMatrix: true}
    sun.matrix = Matrix4x4.createLookAt({0, 0, 0}, {0.5, -1, 0.7}, {0, 1, 0}).inverted()
    result.nodes.add(#move sun)
    result.roots.add(cast(u32, result.nodes.count - 1))
    return result
}

// Renders four frames of `scene`, which traces the scene for its reflections, and returns the last.
func renderTraced(gpu: Prism.IDevice, scene: *const Prism.Scene, settings: Prism.RenderSettings)->Pixel.Image fail
{
    var renderer = try Prism.Renderer.create(gpu, {brdfTableSize: 64, brdfTableSamples: 128})
    renderer.settings = settings
    try renderer.setEnvironment(giSky(), GiSkyOptions)
    try renderer.upload(scene)
    settleUploadedImages(ref renderer)
    var world: Prism.RenderWorld
    world.extract(scene)
    var camera: Prism.OrbitCamera
    camera.target      = {0, 0.6, 0}
    camera.distance    = 5
    camera.pitch       = Angle.fromDegrees(22)
    camera.sceneRadius = 8
    let target = try gpu.createTarget({width: TracedSize, height: TracedSize})
    defer gpu.destroyTarget(target)
    for _ in 4
    {
        try renderer.render(ref world, camera, target, {0, 0, 0, 1})
    }

    Swag.require(renderer.viewPreparation.reflects, "the frames do not trace the scene")
    Swag.require(renderer.rayScene.frame.hasTop() == gpu.features().rayQuery, "the frames do not trace with the queries of the device")
    return try Prism.readTarget(gpu, target)
}

// Returns the settings of these goldens: the scene is traced, and no traced effect shows yet.
func tracedSettings()->Prism.RenderSettings
{
    var result = screenSpaceSettings()
    result.screenSpace.diffuse.enabled     = false
    result.screenSpace.occlusion.enabled   = false
    result.screenSpace.reflections.enabled = false
    result.tracedReflections.enabled       = true
    result.environmentIntensity            = 0.4
    return result
}

// Requires that `traced` is the image of a device without ray queries, but for the pixels where the
// two traversals round their own way, and compares it with its golden.
func checkTraced(traced: *const Pixel.Image, scene: *const Prism.Scene, settings: Prism.RenderSettings, name: string)
{
    let device = expect openCpuGoldenDevice()
    defer closeCpuTestDevice(device)
    let walked = expect renderTraced(device, scene, settings)
    let count  = countDifferent(deref traced, walked)
    Console.println(Format.toString("%: % pixels differ from the traversal in the shaders", name, count))
    Swag.check(count < TracedSize * TracedSize / 50, "the ray queries and the traversal in the shaders do not agree")
    Pixel.Testing.assertImageGolden(traced, name)
}

// The shadow of the sun, traced through the acceleration structures.
#[Swag.TestTag("golden")]
#test
{
    let device = expect openCpuGoldenDevice(rayQuery: true)
    defer closeCpuTestDevice(device)
    let scene    = tracedScene({baseColor: {0.8, 0.8, 0.8, 1}, roughness: 0.9})
    var settings = tracedSettings()
    settings.shadows.enabled = true
    settings.shadows.traced  = {enabled: true, rays: 2}
    let shaded = expect renderTraced(device, ref scene, settings)

    // The floor in front of the beam, in its shadow and beside it.
    Swag.check(shaded.pixelColor(60, 64).r + 40 < shaded.pixelColor(48, 85).r, "the traced shadow shows nothing")
    checkTraced(ref shaded, ref scene, settings, "cpu/raytracing/shadows")
}

// The ambient occlusion, traced through the acceleration structures.
#[Swag.TestTag("golden")]
#test
{
    let device = expect openCpuGoldenDevice(rayQuery: true)
    defer closeCpuTestDevice(device)
    let scene    = tracedScene({baseColor: {0.8, 0.8, 0.8, 1}, roughness: 0.9})
    var settings = tracedSettings()
    settings.screenSpace.debugView         = .AmbientOcclusion
    settings.screenSpace.occlusion.enabled = true
    settings.screenSpace.occlusion.traced  = true
    settings.screenSpace.occlusion.radius  = 1
    let occluded = expect renderTraced(device, ref scene, settings)
    Swag.check(lowestLevel(ref occluded) < 160, "nothing is occluded")
    checkTraced(ref occluded, ref scene, settings, "cpu/raytracing/occlusion")
}

// The reflections of a polished floor, traced through the acceleration structures.
#[Swag.TestTag("golden")]
#test
{
    let device = expect openCpuGoldenDevice(rayQuery: true)
    defer closeCpuTestDevice(device)
    let scene    = tracedScene({baseColor: {0.9, 0.9, 0.9, 1}, metallic: 1, roughness: 0.15})
    var settings = tracedSettings()
    let mirrored = expect renderTraced(device, ref scene, settings)
    checkTraced(ref mirrored, ref scene, settings, "cpu/raytracing/reflections")
}
