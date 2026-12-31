#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Every expected pair of positions below is an instance of Blender 5.3's dependency graph: the
// world position of the origin and of the point (1, 2, 3) of the placed mesh, at frames 0, 5
// and 10 of a file at ten frames per second.

private func requireInstances(scene: *const Scene, name: string, expected: [..] const f32, count: u64)
{
    var meshIndex = NoMesh
    for ref mesh, index in scene.meshes where mesh.name == name
    {
        Swag.require(meshIndex == NoMesh, "one shared mesh")
        meshIndex = cast(u32, index)
    }

    var nodes: Array!{u32}
    for ref node, index in scene.nodes where node.mesh == meshIndex
    {
        nodes.add(cast(u32, index))
    }

    Swag.require(meshIndex != NoMesh and nodes.count == count, name)

    let rig      = AnimationRig.create(scene)
    var instance = AnimationInstance.create(ref rig)
    for player in scene.animations.count
    {
        instance.players.add({clip: cast(u32, player), looping: false})
    }

    for frame in 3_u32
    {
        for ref player in instance.players
        {
            player.time = cast(f32, frame) * 0.5
        }

        instance.evaluateNodes()
        var used: Array!{bool}
        used.resize(count)
        for wanted in count
        {
            let start  = (frame * count + wanted) * 6
            let origin = Vector3{expected[start], expected[start + 1], expected[start + 2]}
            let point  = Vector3{expected[start + 3], expected[start + 4], expected[start + 5]}
            var found  = false
            for node, index in nodes where not used[index]
            {
                let world = instance.nodeWorld(node)
                if world.transformPoint({}).isEqualEpsilon(origin, 1e-3) and
                   world.transformPoint({1, 2, 3}).isEqualEpsilon(point, 1e-3)
                {
                    used[index] = true
                    found       = true
                    break
                }
            }

            Swag.require(found, name)
        }
    }
}

// A mesh that instances its children on vertices, turned along the normals, and one that
// instances them on faces, scaled by their area through a skewed parent inverse and without
// showing itself. Loose vertices track another axis. The Geometry Nodes pebbles were made real
// in Blender before saving, which is the workflow for what only Blender evaluates.
#test
{
    let scene = expect Scene.load(testFixturePath("duplicators-5.3.blend"))
    Swag.require(scene.ignoredExtensions.isEmpty())
    Swag.require(not hasMesh(ref scene, "Panel") and hasMesh(ref scene, "Ball"))
    // Arrow
    let arrow: [72] f32 = [
    // Frame 0
    7.3499, -0.791, -7.1655, 17.2377, -6.7347, -3.7266,
    2.965, 1.7239, -10.9665, 3.1559, 1.4659, -20.4513,
    6.8186, 1.4254, -6.1383, 15.5033, -2.7349, 1.5866,
    5.9202, 0.2254, -13.2624, 15.5198, -5.6753, -10.7903,
    // Frame 5
    7.3499, 1.709, -7.1655, 15.4215, -4.6096, -5.433,
    2.965, 4.2239, -10.9665, 3.6325, 3.7283, -20.1422,
    6.8186, 3.9254, -6.1383, 15.3577, -1.5318, 0.9266,
    5.9202, 2.7254, -13.2624, 13.6015, -3.4321, -12.5352,
    // Frame 10
    7.3499, 4.209, -7.1655, 11.5964, -0.8964, -7.4016,
    2.965, 6.7239, -10.9665, 4.5286, 5.567, -19.6367,
    6.8186, 6.4254, -6.1383, 12.7785, 1.3085, -0.3447,
    5.9202, 5.2254, -13.2624, 9.827, 0.3094, -14.483
    ]
    requireInstances(ref scene, "Arrow", arrow, 4)
    // Chip
    let chip: [36] f32 = [
    // Frame 0
    13.6065, 1.2971, -0.8733, 58.0747, 23.478, 22.5762,
    15.6896, 1.5725, -3.5354, 35.4992, 7.968, -1.5028,
    // Frame 5
    13.6065, 1.2971, -0.8733, 58.0747, 23.478, 22.5762,
    15.6896, 1.5725, -3.5354, 35.4992, 7.968, -1.5028,
    // Frame 10
    13.6065, 1.2971, -0.8733, 58.0747, 23.478, 22.5762,
    15.6896, 1.5725, -3.5354, 35.4992, 7.968, -1.5028
    ]
    requireInstances(ref scene, "Chip", chip, 2)
    // Dot
    let dot: [72] f32 = [
    // Frame 0
    -9, 0.5, -1, -10.4142, 2.5, 1.8284,
    -12, 1.5, 0, -8.4223, 1.9472, -1,
    -10, -2.5, 0, -9, 0.5, -2,
    -10, 0.5, -4, -9, 2.5, -1,
    // Frame 5
    -9, 0.5, -1, -10.4142, 2.5, 1.8284,
    -12, 1.5, 0, -8.4223, 1.9472, -1,
    -10, -2.5, 0, -9, 0.5, -2,
    -10, 0.5, -4, -9, 2.5, -1,
    // Frame 10
    -9, 0.5, -1, -10.4142, 2.5, 1.8284,
    -12, 1.5, 0, -8.4223, 1.9472, -1,
    -10, -2.5, 0, -9, 0.5, -2,
    -10, 0.5, -4, -9, 2.5, -1
    ]
    requireInstances(ref scene, "Dot", dot, 4)
    // Pebble
    let pebble: [126] f32 = [
    // Frame 0
    -2, 0, -19, -1.2218, 1.5947, -19.5927,
    -2, 0, -21, -1.2218, 1.5947, -21.5927,
    0, 0, -19, 0.7782, 1.5947, -19.5927,
    0, 0, -21, 0.7782, 1.5947, -21.5927,
    2, 0, -19, 2.7782, 1.5947, -19.5927,
    2, 0, -21, 2.7782, 1.5947, -21.5927,
    0, 0, 20, 1, 3, 18,
    // Frame 5
    -2, 0, -19, -1.2218, 1.5947, -19.5927,
    -2, 0, -21, -1.2218, 1.5947, -21.5927,
    0, 0, -19, 0.7782, 1.5947, -19.5927,
    0, 0, -21, 0.7782, 1.5947, -21.5927,
    2, 0, -19, 2.7782, 1.5947, -19.5927,
    2, 0, -21, 2.7782, 1.5947, -21.5927,
    0, 0, 20, 1, 3, 18,
    // Frame 10
    -2, 0, -19, -1.2218, 1.5947, -19.5927,
    -2, 0, -21, -1.2218, 1.5947, -21.5927,
    0, 0, -19, 0.7782, 1.5947, -19.5927,
    0, 0, -21, 0.7782, 1.5947, -21.5927,
    2, 0, -19, 2.7782, 1.5947, -19.5927,
    2, 0, -21, 2.7782, 1.5947, -21.5927,
    0, 0, 20, 1, 3, 18
    ]
    requireInstances(ref scene, "Pebble", pebble, 7)

    requireError(try Scene.load(testFixturePath("duplicators-5.3.blend"), {maxInstances: 5}), Errors.OverflowError)
}

private func hasMesh(scene: *const Scene, name: string)->bool
{
    for ref mesh, index in scene.meshes where mesh.name == name
    {
        for ref node in scene.nodes where node.mesh == index
        {
            return true
        }
    }

    return false
}

// Instances that need Blender to evaluate them are reported, and the objects stay where they are.
#test
{
    let scene = expect Scene.load(testFixturePath("duplicators-limits-5.3.blend"))
    Swag.require(scene.ignoredExtensions.count == 1)
    Swag.require(scene.ignoredExtensions[0] == "Blender instances of a modified mesh (make the instances real before saving)")

    // The subdivision of the instancer splits its triangle in six, as Blender shows it.
    Swag.require(scene.triangleCount() == 7)
}
