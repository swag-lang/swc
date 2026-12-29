#global private

using Core, Core.Math

// Different prototypes and both windings stay separate draws, and a recording
// boundary never cuts the instances of one compatible run.
#test
{
    const Placements = 4097_u32
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    var scene = screenCube()
    scene.meshes.addBorrowed(ref scene.meshes[0])
    expect renderer.upload(ref scene)

    var world: RenderWorld
    world.extract(ref scene)
    for index in 1 until Placements
    {
        let scale = Matrix4x4.createScale({(index & 2) ? -1 : 1, 1, 1})
        let at = Vector3{cast(f32, index % 64) * 1.15 - 36, 0,
                         cast(f32, index / 64) * 1.15 - 36}
        discard world.add(cast(u32, index & 1), scale.multiplied(Matrix4x4.createTranslation(at)))
    }

    var camera: OrbitCamera
    camera.fit(world.bounds())
    let target = expect gpu.createTarget({width: 48, height: 48})
    defer gpu.destroyTarget(target)
    renderer.settings = RenderSettings{neutralLighting: true, samples: 1, drawsPerList: 256, balanceLists: false}
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})

    var checked: u32
    for ref pass in renderer.graph.passes where pass.name == "depth prepass" or pass.name == "forward"
    {
        Swag.require(pass.listCount == 1, "an instance run was split by recording")
        var count, instances: u32
        for ref command in renderer.graph.lists[pass.firstList].commands where command.kind == .DrawIndexed
        {
            count += 1
            instances += command.instances
        }

        Swag.require(count == 4 and instances == Placements)
        checked += 1
    }
    Swag.require(checked == 2)
}

// Expanding a range across the CPU runs keeps the trailing GPU bucket positions.
#test
{
    let starts: [3] u32 = [0, 3, 7]
    let draws = FrameDraws{opaqueRuns: starts}
    let expanded = draws.expandOpaque({1, 5})
    Swag.require(expanded.first == 3 and expanded.count == 8)
    let runs = draws.runBounds({1, 5})
    Swag.require(runs.count == 2 and runs[0] == 3 and runs[1] == 7)
    let tail = draws.expandOpaque({3, 2})
    Swag.require(tail.first == 8 and tail.count == 2)
}
