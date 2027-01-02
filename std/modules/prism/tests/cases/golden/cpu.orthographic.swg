#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Returns a floor that recedes under a row of boxes, a mirror and a glass ball, lit by a sun and
// by two lamps.
func hall()->Scene
{
    var result: #returntype
    result.materials.add(lambertian({0.7, 0.7, 0.65}))
    result.materials.add(lambertian({0.8, 0.25, 0.15}))
    result.materials.add(Material{baseColor: {0.95, 0.95, 0.95, 1}, metallic: 1, roughness: 0.05})
    result.materials.add(Material{baseColor: {0.8, 0.95, 1, 1}, metallic: 0, roughness: 0, transmission: 1})

    var floor: Array!{Primitive}
    var ground = primitiveOf(0)
    addQuad(ref ground, {-4, 0, 6}, {8, 0, 0}, {0, 0, -12})
    floor.add(#move ground)
    placeMesh(ref result, #move floor)
    for box in 4_u32
    {
        let z = 4 - 2.6 * cast(f32, box)
        addBoxNode(ref result, {-2.4, 0, z - 1}, {-1.2, 1.4, z})
        result.meshes[box + 1].primitives[0].material = box == 2 ? 2_u32 : 1
    }

    var parts: Array!{Primitive}
    var ball = primitiveOf(3)
    addSphere(ref ball, 0.9, 16)
    parts.add(#move ball)
    placeMesh(ref result, #move parts)
    result.nodes[5].translation = {1.4, 1, 1.5}

    result.lights.add(Light{kind: .Directional, intensity: 0.9})
    result.lights.add(Light{color: {0.3, 0.6, 1}, intensity: 10, range: 6})
    result.lights.add(Light{kind: .Spot, color: {1, 0.7, 0.3}, intensity: 20, range: 8, outerConeAngle: Angle.fromDegrees(35)})
    result.nodes.add(Node{light: 0, rotation: Quaternion.fromAxisAngle({1, 0, 0}, Angle.fromDegrees(-55).radians)})
    result.nodes.add(Node{light: 1, translation: {1, 1.6, -3.5}})
    result.nodes.add(Node{light: 2, translation: {2.5, 4, 4}, rotation: Quaternion.fromAxisAngle({1, 0, 0}, Angle.fromDegrees(-90).radians)})
    result.roots.add([6, 7, 8])
    return result
}

// Renders `frames` frames of `world` with a renderer that starts from nothing while the camera moves
// by `step` between them, and returns the last.
func settle(scene: *const Scene, settings: RenderSettings, camera: OrbitCamera, frames: u32, step = Vector3{}, withGrid = false)->Pixel.Image fail
{
    var rig = try GoldenRig.open()
    defer rig.close()
    rig.renderer.settings = settings
    try rig.renderer.upload(scene)
    settleUploadedImages(rig.renderer)
    var world: RenderWorld
    world.extract(scene)
    let grid = Memory.new!{DebugDraw.Grid}()
    let gridDrawn: IRenderOverlay = grid
    defer
    {
        gridDrawn.release(rig.gpu)
        Memory.delete(grid)
    }

    grid.set({visible: withGrid, cellSize: 0.5, majorEvery: 4, height: -0.3})
    let overlays: [1] IRenderOverlay = [gridDrawn]
    var view   = camera
    let target = try rig.gpu.createTarget({width: 64, height: 64})
    defer rig.gpu.destroyTarget(target)
    for index in frames
    {
        view.target = camera.target + step * cast(f32, index)
        try rig.renderer.render(ref world, view, target, {0, 0, 0, 1}, overlays[0 until (withGrid ? 1 : 0)])
    }

    return try Prism.readTarget(rig.gpu, target)
}

// Returns a view of `hall` without perspective.
func hallView(scene: *const Scene)->OrbitCamera
{
    var result = orbit(scene, 32, 28)
    result.halfHeight = 4.2
    return result
}

// Requires that `camera`, orthographic, shows what a perspective camera tends to as it moves away
// with a narrowing field of view, but for the samples at the edges, and checks its golden `name`.
func checkLimit(scene: *const Scene, name: string, settings: RenderSettings, frames: u32 = 1, step = Vector3{}, limit = 3_f32)
{
    let camera  = hallView(scene)
    var distant = camera
    distant.halfHeight  = 0
    distant.verticalFov = Angle.fromDegrees(1)
    distant.distance    = camera.halfHeight / Math.tan(distant.verticalFov.radians * 0.5)

    var image = expect settle(scene, settings, camera, frames, step)
    goldenCheck(ref image, Format.toString("cpu/orthographic/%", name))
    Swag.check(meanDifference(image, expect settle(scene, settings, distant, frames, step)) < limit, "the orthographic view differs from a distant perspective")
}

// Shadow cascades, shadow pages, light clusters and transmission agree with parallel view rays.
#[Swag.TestTag("golden")]
#test
{
    let scene    = hall()
    var settings = cpuRenderSettings()
    checkLimit(ref scene, "lit", settings)
    settings.shadows.virtual.enabled = true
    checkLimit(ref scene, "paged", settings, 3)
}

// So do ambient occlusion, and the history of a view that moves.
#[Swag.TestTag("golden")]
#test
{
    let scene = hall()
    checkLimit(ref scene, "occlusion", screenSpaceSettings(.AmbientOcclusion), 3, limit: 0.5)

    var moving = cpuRenderSettings()
    moving.screenSpace.enabled              = true
    moving.screenSpace.occlusion.enabled    = false
    moving.screenSpace.reflections.enabled  = false
    moving.screenSpace.diffuse.enabled      = false
    moving.screenSpace.antiAliasing.enabled = true
    checkLimit(ref scene, "moving", moving, 6, {0.03, 0, 0.05})
}

// How far an orthographic camera stands changes nothing: reflections, screen-space light and
// contact shadows measure their tolerances on the height of the view.
#[Swag.TestTag("golden")]
#test
{
    let scene    = hall()
    var settings = screenSpaceSettings()
    settings.environmentIntensity       = 0.25
    settings.contactShadows.enabled     = true
    settings.contactShadows.maxDistance = 0.4
    var camera = hallView(ref scene)
    var image  = expect settle(ref scene, settings, camera, 3)
    goldenCheck(ref image, "cpu/orthographic/screen")
    camera.distance *= 12
    Swag.check(meanDifference(image, expect settle(ref scene, settings, camera, 3)) < 0.5, "the distance of the camera changes the image")
}

// Probe lighting, the volumetric fog, whose depth starts at the camera, and the ground grid.
#[Swag.TestTag("golden")]
#test
{
    let scene  = hall()
    let camera = hallView(ref scene)
    var probes = screenSpaceSettings()
    probes.environmentIntensity       = 0.25
    probes.globalIllumination.enabled = true
    var image = expect settle(ref scene, probes, camera, 3)
    goldenCheck(ref image, "cpu/orthographic/probes")

    var fog = cpuRenderSettings()
    fog.screenSpace.enabled         = true
    fog.volumetricFog.enabled       = true
    fog.volumetricFog.density       = 0.06
    fog.volumetricFog.noiseStrength = 0
    fog.volumetricFog.slices        = 32
    fog.volumetricFog.maxDistance   = 40
    image = expect settle(ref scene, fog, camera, 3)
    goldenCheck(ref image, "cpu/orthographic/fog")

    image = expect settle(ref scene, cpuRenderSettings(), camera, 1, withGrid: true)
    goldenCheck(ref image, "cpu/orthographic/grid")
}
