#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Count visible changes in hard shadow coverage, independent of edge filtering.
func changedShadowPixels(a, b: Pixel.Image)->u32
{
    var pixels = 0_u32
    for y in a.height
    {
        for x in a.width
        {
            let first  = a.pixelColor(x, y)
            let second = b.pixelColor(x, y)
            pixels += Math.abs(cast(s32, first.r) - second.r) > 16 ? 1 : 0
        }
    }

    return pixels
}

// A morph-only swing can cover several virtual levels even with the caster
// and camera roots fixed. Cached pages must keep up with the new silhouette.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().compute or not gpu.features().sampledDepth
    {
        reportSkippedCase()
        return
    }

    var scene: Scene
    scene.materials.add(lambertian({0.64, 0.56, 0.46}))
    addBoxNode(ref scene, {-15, -0.25, -19}, {15, 0, 11})
    addBoxNode(ref scene, {-0.1, 0, -0.1}, {0.1, 2.67, 0.1})
    addBoxNode(ref scene, {-2.7, 2.45, -0.38}, {2.7, 2.78, 0.38})
    let yaw = Angle.fromDegrees(75)
    var morph: MorphTarget
    for point in scene.meshes[2].primitives[0].positions
    {
        let rotated = Vector3{point.x * yaw.cos() + point.z * yaw.sin(), point.y,
                              point.z * yaw.cos() - point.x * yaw.sin()}
        morph.positions.add(rotated - point)
    }

    scene.meshes[2].primitives[0].targets.add(#move morph)
    scene.meshes[2].weights.add(0)
    var world: RenderWorld
    world.extract(ref scene)
    let arm = world.instancesOf(2)[0]
    world.setLocalBounds(arm, Bounds{{-3.1, 2.0, -3.1}, {3.1, 3.05, 3.1}})
    let sun = Matrix4x4.createLookAt({}, {-0.33, -0.74, -0.58}, Vector3.UnitY).inverted()
    discard world.addLight({kind: .Directional, intensity: 3.2}, sun)

    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false},
                                                brdfTableSize: 8, brdfTableSamples: 4})
    expect renderer.upload(ref scene)
    var settings = cpuRenderSettings()
    settings.screenSpace.enabled = true
    settings.screenSpace.occlusion.enabled = false
    settings.screenSpace.diffuse.enabled = false
    settings.screenSpace.reflections.enabled = false
    settings.screenSpace.antiAliasing.enabled = false
    settings.environmentIntensity = 0
    settings.shadows.softShadows = false
    settings.shadows.virtual = {enabled: true, poolSize: 2048, pagesPerFrame: 128, fullPagesPerFrame: 128}
    renderer.settings = settings
    let camera = OrbitCamera{target: {-0.5, 0.25, -2.2}, distance: 14.1, yaw: Angle.fromDegrees(34),
                             pitch: Angle.fromDegrees(23.7), verticalFov: Angle.fromDegrees(48),
                             sceneRadius: 23, nearClip: 0.14}
    let target = expect gpu.createTarget({width: 384, height: 216})
    defer gpu.destroyTarget(target)
    world.setMorphWeights(arm, [0.12_f32])
    for _ in 9
    {
        expect renderer.render(ref world, camera, target, {})
    }

    Swag.require(renderer.virtualShadowStats().primed == 1, "the receiver is still using cascades")

    // Let the cache place moving-caster slots before checking continuous motion.
    world.setMorphWeights(arm, [0.36_f32])
    for _ in 10
    {
        expect renderer.render(ref world, camera, target, {})
    }

    var previous = expect Prism.readTarget(gpu, target)
    for pose in [0.69_f32, 0.98_f32]
    {
        world.setMorphWeights(arm, [pose])
        expect renderer.render(ref world, camera, target, {})
        let live = expect Prism.readTarget(gpu, target)
        for _ in 9
        {
            expect renderer.render(ref world, camera, target, {})
        }

        let settled = expect Prism.readTarget(gpu, target)
        let moved   = changedShadowPixels(previous, settled)
        let stale   = changedShadowPixels(live, settled)
        Swag.require(moved > 180, "the pose barely changes the visible shadow")
        Swag.check(stale * 4 < moved, Format.toString("pose % leaves % stale pixels out of % changed", pose, stale, moved))
        previous = #move settled
    }

    Swag.require(device.stats().stateMismatches == 0)
}
