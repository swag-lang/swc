#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// A view that missed pose uploads can still measure rigid motion from its own
// last frame, but it has no previous deformation for the intervening poses.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    var scene = texturedSquares(1, {})
    scene.materials[0] = {unlit: true}
    var morph: MorphTarget
    let shift = Vector3{0.6, 0, 0}
    morph.positions.add([shift, shift, shift, shift])
    scene.meshes[0].primitives[0].targets.add(#move morph)
    scene.meshes[0].weights.add(0)

    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    renderer.settings.solarSky.enabled = false
    renderer.settings.screenSpace.enabled = true
    renderer.settings.screenSpace.debugView = .MotionVectors
    expect renderer.upload(ref scene)

    var world: RenderWorld
    world.extract(ref scene)
    let instance = world.instancesOf(0)[0]
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let first = expect gpu.createTarget({width: 64, height: 64})
    let second = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(second)
    defer gpu.destroyTarget(first)
    let views: [2] RenderView = [
        {view: renderer.createView(), camera: camera, target: first, settings: renderer.settings},
        {view: renderer.createView(), camera: camera, target: second, settings: renderer.settings}]

    func motion(gpu: IDevice, target: TargetHandle)->u8 => (expect Prism.readTarget(gpu, target)).pixelColor(32, 32).r

    func publishMorph(world: *RenderWorld, scene: *Scene, weight: f32)
    {
        scene.meshes[0].weights[0] = weight
        world.refresh(scene, [], [0_u32])
    }

    expect renderer.renderViews(ref world, views)
    let stationary = motion(gpu, second)
    Swag.require(stationary > 50 and stationary < 205)
    for gap in [1, 3, 10]
    {
        publishMorph(ref world, ref scene, 0)
        expect renderer.renderViews(ref world, views)
        publishMorph(ref world, ref scene, 0.25)
        for _ in gap
        {
            expect renderer.renderViews(ref world, views[until 1])
        }

        publishMorph(ref world, ref scene, 0.75)
        expect renderer.renderViews(ref world, views)
        Swag.check(Math.abs(cast(s32, motion(gpu, first)) - stationary) > 10, "a consecutive view lost deformation motion")
        Swag.check(motion(gpu, second) == stationary, "a rejoining view used another view's last pose")

        publishMorph(ref world, ref scene, 1)
        expect renderer.renderViews(ref world, views)
        let resumed = motion(gpu, first)
        Swag.check(Math.abs(cast(s32, resumed) - stationary) > 5 and motion(gpu, second) == resumed,
                   "the rejoining view did not recover its own pose history")

        expect renderer.renderViews(ref world, views)
        Swag.check(motion(gpu, first) == stationary and motion(gpu, second) == stationary)
    }

    let identity = Matrix4x4.createIdentity()
    let moved = Matrix4x4.createTranslation({0.15, 0, 0})
    world.setMorphWeights(instance, [0.25])
    expect renderer.renderViews(ref world, views)
    world.setTransform(instance, moved)
    expect renderer.renderViews(ref world, views)
    let rigid = motion(gpu, second)
    Swag.require(Math.abs(cast(s32, rigid) - stationary) > 5)

    world.setTransform(instance, identity)
    expect renderer.renderViews(ref world, views)
    world.setMorphWeights(instance, [0.75])
    expect renderer.renderViews(ref world, views[until 1])
    world.setMorphWeights(instance, [0.25])
    world.setTransform(instance, moved)
    expect renderer.renderViews(ref world, views)
    Swag.check(motion(gpu, second) == rigid, "discarding stale poses also discarded the view's rigid motion")

    world.remove(instance)
    let reused = world.addDeformed(0, Matrix4x4.createIdentity(), 0, 1)
    Swag.require(reused.slot == instance.slot and reused.generation != instance.generation)
    expect renderer.renderViews(ref world, views)
    Swag.check(motion(gpu, first) == stationary and motion(gpu, second) == stationary,
               "a reused slot inherited deformation motion")
}
