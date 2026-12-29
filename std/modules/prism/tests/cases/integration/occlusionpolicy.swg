#global private

using Core, Core.Math

// An open view can stop building the second phase. Moving an occluder or
// resetting the camera starts it again without losing current-frame coverage.
#[Swag.TestTag("integration.renderer.vulkan.long")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    let features = gpu.features()
    if not Renderer.supportsInstanceCulling(features) or not features.storageTextures or not features.sampledDepth
    {
        reportSkippedCase()
        return
    }

    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    var scene = screenCube()
    scene.nodes[0].translation = {0, 0, -0.5}
    scene.nodes[0].scale = {0.2, 0.2, 0.2}
    scene.materials[0] = Material{unlit: true, baseColor: {0.6, 0.25, 0.8, 1}}
    scene.materials.add(Material{unlit: true, baseColor: {0.1, 0.7, 0.4, 1}})
    addSquare(ref scene, 1.32, 0.6, 1)
    expect renderer.upload(ref scene)

    var world: RenderWorld
    world.extract(ref scene)
    var door = world.instanceOf(1)
    let scale = Matrix4x4.createScale({0.032, 0.032, 0.032})
    for index in OcclusionPolicy.MinSlots
    {
        let at = Vector3{cast(f32, index % 64) * 0.036 + 6, cast(f32, index / 64) * 0.036 - 1.14, -0.5}
        discard world.add(0, scale.multiplied(Matrix4x4.createTranslation(at)))
    }

    let a = expect gpu.createTarget({width: 80, height: 80})
    let b = expect gpu.createTarget({width: 80, height: 80})
    defer gpu.destroyTarget(a)
    defer gpu.destroyTarget(b)
    let camera = frontCamera()
    let settings = RenderSettings{neutralLighting: true, toneMapper: .Clamp, samples: 1, gpuCulling: true, gpuOcclusion: false}
    var views: [2] RenderView = [
        {view: renderer.createView(), camera: camera, target: a, settings: settings},
        {view: renderer.createView(), camera: camera, target: b, settings: settings}]
    views[1].settings.gpuOcclusion = true
    let culling = ref (unwrap renderer.stateOf(views[1].view)).gpuCulling
    for doorX, step in [6_f32, 0_f32, 6_f32]
    {
        let transform = Matrix4x4.createTranslation({doorX, 0, 0})
        if step == 2
        {
            let removed = door
            world.remove(removed)
            door = world.add(1, transform)
            Swag.require(door.slot == removed.slot and door.generation != removed.generation)
        }
        else
        {
            world.setTransform(door, transform)
        }

        for frame in 10
        {
            expect renderer.renderViews(ref world, views)
            if frame == 0
            {
                Swag.require(culling.instanceSecond, "the world edit must restart occlusion")
            }

            if frame == 0 or frame == 9
            {
                Swag.require(countDifferent(expect readTarget(gpu, a), expect readTarget(gpu, b)) == 0)
            }
        }

        Swag.require(culling.instanced and culling.instanceSecond == (doorX == 0),
                     Format.toString("door %, sampled open %, age %, next sample %", doorX,
                                     culling.occlusionPolicy.open, culling.occlusionPolicy.age, culling.occlusionPolicy.next))
        if not step
        {
            // Periodically probe the stable view while the other view is skipped.
            var probed = false
            for _ in OcclusionPolicy.Interval
            {
                expect renderer.renderViews(ref world, views[1 until 2])
                if culling.instanceSecond
                {
                    probed = true
                    break
                }
            }

            Swag.require(probed)
        }
    }

    expect renderer.resetView(views[1].view)
    expect renderer.renderViews(ref world, views)
    Swag.require(culling.instanceSecond)
    Swag.require(countDifferent(expect readTarget(gpu, a), expect readTarget(gpu, b)) == 0)
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}
