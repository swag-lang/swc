#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// A file authored with Blender 5.3; the values are what Blender evaluates for it, turned to Y up.

private const CreasedPoints: [294] f32 = [
    -0.8981, -0.9271, 0.8981,  0.6566, -0.9063, 0.6566,  0.6566, -0.9063, -0.6566,
    -0.6566, -0.9063, -0.6566,  -0.6667, 1, 0.6667,  0.6667, 1, 0.6667,
    0.6667, 1, -0.6667,  -0.6667, 1, -0.6667,  -0.4948, -0.9375, 0.9225,
    -0.0365, -0.9375, 0.8958,  0.3691, -0.9375, 0.806,  -0.9225, -0.9375, 0.4948,
    -0.8958, -0.9375, 0.0365,  -0.806, -0.9375, -0.3691,  0.3737, -0.9375, -0.8014,
    0, -0.9375, -0.8594,  -0.3737, -0.9375, -0.8014,  0.8014, -0.9375, 0.3737,
    0.8594, -0.9375, 0,  0.8014, -0.9375, -0.3737,  -0.8542, 1, 0.3646,
    -0.9167, 1, 0,  -0.8542, 1, -0.3646,  -0.3646, 1, 0.8542,
    0, 1, 0.9167,  0.3646, 1, 0.8542,  0.8542, 1, 0.3646,
    0.9167, 1, 0,  0.8542, 1, -0.3646,  0.3646, 1, -0.8542,
    0, 1, -0.9167,  -0.3646, 1, -0.8542,  -0.7674, -0.5, 0.7674,
    -0.6944, 0, 0.6944,  -0.6701, 0.5, 0.6701,  0.6667, -0.5, 0.6667,
    0.6667, 0, 0.6667,  0.6667, 0.5, 0.6667,  0.6667, -0.5, -0.6667,
    0.6667, 0, -0.6667,  0.6667, 0.5, -0.6667,  -0.6667, -0.5, -0.6667,
    -0.6667, 0, -0.6667,  -0.6667, 0.5, -0.6667,  -0.5001, -1, 0.5001,
    -0.48, -1, 0.0217,  -0.4333, -1, -0.4278,  -0.0217, -1, 0.48,
    -0.0069, -1, 0.0069,  -0.0009, -1, -0.4575,  0.4278, -1, 0.4333,
    0.4575, -1, 0.0009,  0.4304, -1, -0.4304,  -0.4306, 1, 0.4306,
    0, 1, 0.4583,  0.4306, 1, 0.4306,  -0.4583, 1, 0,
    0, 1, 0,  0.4583, 1, 0,  -0.4306, 1, -0.4306,
    0, 1, -0.4583,  0.4306, 1, -0.4306,  -0.4304, -0.5, 0.92,
    -0.0217, -0.5, 0.9384,  0.3619, -0.5, 0.8569,  -0.3845, 0, 0.8741,
    -0.0069, 0, 0.9236,  0.3637, 0, 0.855,  -0.3671, 0.5, 0.8567,
    -0.0009, 0.5, 0.9175,  0.3645, 0.5, 0.8543,  0.8542, -0.5, 0.3646,
    0.9167, -0.5, 0,  0.8542, -0.5, -0.3646,  0.8542, 0, 0.3646,
    0.9167, 0, 0,  0.8542, 0, -0.3646,  0.8542, 0.5, 0.3646,
    0.9167, 0.5, 0,  0.8542, 0.5, -0.3646,  0.3646, -0.5, -0.8542,
    0, -0.5, -0.9167,  -0.3646, -0.5, -0.8542,  0.3646, 0, -0.8542,
    0, 0, -0.9167,  -0.3646, 0, -0.8542,  0.3646, 0.5, -0.8542,
    0, 0.5, -0.9167,  -0.3646, 0.5, -0.8542,  -0.8569, -0.5, -0.3619,
    -0.9384, -0.5, 0.0217,  -0.92, -0.5, 0.4304,  -0.855, 0, -0.3637,
    -0.9236, 0, 0.0069,  -0.8741, 0, 0.3845,  -0.8543, 0.5, -0.3645,
    -0.9175, 0.5, 0.0009,  -0.8567, 0.5, 0.3671
]

private const SheetPoints: [243] f32 = [
    4, 0, 0,  5, 0, 0,  6, 0, 0,
    4, 0, -1,  5, 0.2222, -1,  6, 0, -1,
    4, 0, -2,  5, 0, -2,  6, 0, -2,
    4, 0, -0.25,  4, 0, -0.5,  4, 0, -0.75,
    4.25, 0, 0,  4.5, 0, 0,  4.75, 0, 0,
    5, 0.0816, -0.25,  5, 0.1528, -0.5,  5, 0.2031, -0.75,
    4.25, 0.0816, -1,  4.5, 0.1528, -1,  4.75, 0.2031, -1,
    5.25, 0, 0,  5.5, 0, 0,  5.75, 0, 0,
    6, 0, -0.25,  6, 0, -0.5,  6, 0, -0.75,
    5.25, 0.2031, -1,  5.5, 0.1528, -1,  5.75, 0.0816, -1,
    4, 0, -1.25,  4, 0, -1.5,  4, 0, -1.75,
    5, 0.2031, -1.25,  5, 0.1528, -1.5,  5, 0.0816, -1.75,
    4.25, 0, -2,  4.5, 0, -2,  4.75, 0, -2,
    6, 0, -1.25,  6, 0, -1.5,  6, 0, -1.75,
    5.25, 0, -2,  5.5, 0, -2,  5.75, 0, -2,
    4.25, 0.03, -0.25,  4.5, 0.0561, -0.25,  4.75, 0.0746, -0.25,
    4.25, 0.0561, -0.5,  4.5, 0.105, -0.5,  4.75, 0.1396, -0.5,
    4.25, 0.0746, -0.75,  4.5, 0.1396, -0.75,  4.75, 0.1857, -0.75,
    5.25, 0.0746, -0.25,  5.5, 0.0561, -0.25,  5.75, 0.03, -0.25,
    5.25, 0.1396, -0.5,  5.5, 0.105, -0.5,  5.75, 0.0561, -0.5,
    5.25, 0.1857, -0.75,  5.5, 0.1396, -0.75,  5.75, 0.0746, -0.75,
    4.25, 0.0746, -1.25,  4.5, 0.1396, -1.25,  4.75, 0.1857, -1.25,
    4.25, 0.0561, -1.5,  4.5, 0.105, -1.5,  4.75, 0.1396, -1.5,
    4.25, 0.03, -1.75,  4.5, 0.0561, -1.75,  4.75, 0.0746, -1.75,
    5.25, 0.1857, -1.25,  5.5, 0.1396, -1.25,  5.75, 0.0746, -1.25,
    5.25, 0.1396, -1.5,  5.5, 0.105, -1.5,  5.75, 0.0561, -1.5,
    5.25, 0.0746, -1.75,  5.5, 0.0561, -1.75,  5.75, 0.03, -1.75
]

private const RoundedPoints: [75] f32 = [
    8.1641, 0, -0.1641,  9, 0, 0,  9.8359, 0, -0.1641,
    8, 0, -1,  9, 0.2222, -1,  10, 0, -1,
    8.1641, 0, -1.8359,  9, 0, -2,  9.8359, 0, -1.8359,
    8.0208, 0, -0.5208,  8.5208, 0, -0.0208,  9, 0.1528, -0.5,
    8.5, 0.1528, -1,  9.4792, 0, -0.0208,  9.9792, 0, -0.5208,
    9.5, 0.1528, -1,  8.0208, 0, -1.4792,  9, 0.1528, -1.5,
    8.5208, 0, -1.9792,  9.9792, 0, -1.4792,  9.4792, 0, -1.9792,
    8.5035, 0.105, -0.5035,  9.4965, 0.105, -0.5035,  8.5035, 0.105, -1.4965,
    9.4965, 0.105, -1.4965
]

private const SimplePoints: [78] f32 = [
    11, -1, 1,  13, -1, 1,  13, -1, -1,
    11, -1, -1,  11, 1, 1,  13, 1, 1,
    13, 1, -1,  11, 1, -1,  12, -1, 1,
    11, -1, 0,  12, -1, -1,  13, -1, 0,
    11, 1, 0,  12, 1, 1,  13, 1, 0,
    12, 1, -1,  11, 0, 1,  13, 0, 1,
    13, 0, -1,  11, 0, -1,  12, -1, 0,
    12, 1, 0,  12, 0, 1,  13, 0, 0,
    12, 0, -1,  11, 0, 0
]

private const CreasedCoords: [60] f32 = [
    -0.9384, -0.5, 0.0217, 0.8333, 0.375,  -0.9236, 0, 0.0069, 0.8333, 0.25,  -0.9225, -0.9375, 0.4948, 0.0833, 1,
    -0.9225, -0.9375, 0.4948, 0.9167, 0.5,  -0.92, -0.5, 0.4304, 0.9167, 0.375,  -0.9175, 0.5, 0.0009, 0.8333, 0.125,
    -0.9167, 1, 0, 0.3333, 0.75,  -0.9167, 1, 0, 0.8333, 0,  -0.8981, -0.9271, 0.8981, 0, 1,
    -0.8981, -0.9271, 0.8981, 0.6667, 1,  -0.8981, -0.9271, 0.8981, 1, 0.5,  -0.8958, -0.9375, 0.0365, 0.1667, 1
]

private const BentPoints: [75] f32 = [
    12.1641, -0.0319, -24.1705,  13, -0.1947, -24.0395,  13.8359, -0.2936, -24.2236,
    12, 0, -25,  13, 0.4269, -24.9135,  14, 0, -25,
    12.1641, 0.0319, -25.8295,  13, 0.1947, -25.9605,  13.8359, 0.2936, -25.7764,
    12.0208, -0.0041, -24.5217,  12.5208, -0.1014, -24.0414,  13, 0.1961, -24.4602,
    12.5, 0.2935, -24.9405,  13.4792, -0.2799, -24.0776,  13.9792, -0.1825, -24.5578,
    13.5, 0.2935, -24.9405,  12.0208, 0.0041, -25.4783,  13, 0.3909, -25.4208,
    12.5208, 0.1014, -25.9586,  13.9792, 0.1825, -25.4422,  13.4792, 0.2799, -25.9224,
    12.5035, 0.1524, -24.4726,  13.4965, 0.0578, -24.4918,  12.5035, 0.2511, -25.4456,
    13.4965, 0.3458, -25.4264
]

private const ArcPoints: [39] f32 = [
    0, 0, -8,  0.1748, -0.0157, -8.2061,  0.3213, -0.0501, -8.4215,
    0.4584, -0.0845, -8.6274,  0.6046, -0.1002, -8.805,  0.7789, -0.0783, -8.9354,
    1, 0, -9,  1.2602, 0.1428, -8.9746,  1.4455, 0.2952, -8.8551,
    1.5839, 0.4571, -8.6697,  1.7037, 0.6286, -8.4466,  1.833, 0.8095, -8.2139,
    2, 1, -8
]
private const RingPoints: [12] f32 = [
    4, 0, -8,  5, 0, -8,  5, 0, -9,
    4, 0, -9
]
private const NurbsPoints: [18] f32 = [
    8, 0, -8,  8.6, 0, -8.576,  9.2, 0, -8.288,
    9.8, 0, -7.712,  10.4, 0, -7.424,  11, 0, -8
]
private const LoopPoints: [48] f32 = [
    13, 0, -8,  13.4375, 0, -8.0625,  13.75, 0, -8.25,
    13.9375, 0, -8.5625,  14, 0, -9,  13.9375, 0, -9.4375,
    13.75, 0, -9.75,  13.4375, 0, -9.9375,  13, 0, -10,
    12.5625, 0, -9.9375,  12.25, 0, -9.75,  12.0625, 0, -9.4375,
    12, 0, -9,  12.0625, 0, -8.5625,  12.25, 0, -8.25,
    12.5625, 0, -8.0625
]

private func nodeNamed(scene: *const Scene, name: string)->u64
{
    for node, index in scene.nodes where node.name == name and node.mesh != NoMesh
    {
        return index
    }

    Swag.require(false, name)
    return 0
}

// The vertices of the faces, or else of the wires, of a node in the world.
private func worldPoints(scene: *const Scene, name: string)->Array!{Vector3}
{
    let index  = nodeNamed(scene, name)
    let world  = scene.worldTransforms()[index]
    let mesh   = ref scene.meshes[scene.nodes[index].mesh]
    var result: #returntype
    for primitive in mesh.primitives
    {
        for position in primitive.positions
        {
            result.add(world.transformPoint(position))
        }
    }

    for marks in mesh.marks
    {
        for position in marks.positions
        {
            result.add(world.transformPoint(position))
        }
    }

    return result
}

private func isAmong(points: [..] const Vector3, point: Vector3, tolerance: f32)->bool
{
    for candidate in points
    {
        if candidate.isEqualEpsilon(point, tolerance)
        {
            return true
        }
    }

    return false
}

// Both sets hold the same places.
private func requirePoints(scene: *const Scene, name: string, expected: [..] const f32, tolerance: f32 = 2e-4)
{
    let points = worldPoints(scene, name)
    var reference: Array!{Vector3}
    for index in expected.count / 3
    {
        reference.add({expected[index * 3], expected[index * 3 + 1], expected[index * 3 + 2]})
    }

    for point in reference
    {
        Swag.require(isAmong(points.toSlice(), point, tolerance), name)
    }

    for point in points
    {
        Swag.require(isAmong(reference.toSlice(), point, tolerance), name)
    }
}

private func requireBox(scene: *const Scene, name: string, triangles: u64, low, high: Vector3)
{
    var box: Bounds
    for point in worldPoints(scene, name)
    {
        box.add(point)
    }

    var count = 0_u64
    for primitive in scene.meshes[scene.nodes[nodeNamed(scene, name)].mesh].primitives
    {
        count += primitive.triangleCount()
    }

    Swag.require(count == triangles, name)
    Swag.require(box.min.isEqualEpsilon(low, 2e-3) and box.max.isEqualEpsilon(high, 2e-3), name)
}

private func requirePlacement(scene: *const Scene, name: string, origin, x, y: Vector3)
{
    let world = scene.worldTransforms()[nodeNamed(scene, name)]
    Swag.require(world.transformPoint({0, 0, 0}).isEqualEpsilon(origin, 2e-3), name)
    Swag.require(world.transformPoint({1, 0, 0}).isEqualEpsilon(x, 2e-3), name)
    Swag.require(world.transformPoint({0, 1, 0}).isEqualEpsilon(y, 2e-3), name)
}

private func markCount(scene: *const Scene, name: string, kind: MarkKind)->u64
{
    var result = 0_u64
    for marks in scene.meshes[scene.nodes[nodeNamed(scene, name)].mesh].marks where marks.kind == kind
    {
        result += marks.count()
    }

    return result
}

// Subdivision Surface: creased edges and vertices, boundaries, and simple splits.
#test
{
    let scene = expect Scene.load(testFixturePath("geometry-5.3.blend"))
    requirePoints(ref scene, "Creased", CreasedPoints)
    requirePoints(ref scene, "Sheet", SheetPoints)
    requirePoints(ref scene, "Simple", SimplePoints)

    // Blender approximates the corners of a smooth boundary.
    requirePoints(ref scene, "Rounded", RoundedPoints, 3e-3)
    requireBox(ref scene, "Creased", 192, {-0.9384, -1, -0.9167}, {0.9167, 1, 0.9384})
    requireBox(ref scene, "Sheet", 128, {4, 0, -2}, {6, 0.2222, 0})
    requireBox(ref scene, "Simple", 48, {11, -1, -1}, {13, 1, 1})

    // The UV map splits the faces as they do, and keeps its boundaries straight.
    let index     = nodeNamed(ref scene, "Creased")
    let world     = scene.worldTransforms()[index]
    let primitive = ref scene.meshes[scene.nodes[index].mesh].primitives[0]
    for reference in CreasedCoords.count / 5
    {
        let at = reference * 5
        let point = Vector3{CreasedCoords[at], CreasedCoords[at + 1], CreasedCoords[at + 2]}
        var found = false
        for position, vertex in primitive.positions where world.transformPoint(position).isEqualEpsilon(point, 2e-4)
        {
            let uv = primitive.texCoordSets[0][vertex]
            if Math.abs(uv.x - CreasedCoords[at + 3]) < 2e-3 and Math.abs(uv.y - CreasedCoords[at + 4]) < 2e-3
            {
                found = true
            }
        }

        Swag.require(found)
    }
}

// Shape keys and vertex groups follow the points that the subdivision adds: the posed mesh is
// close to the subdivision of the posed control mesh, which Blender shows.
#test
{
    let scene     = expect Scene.load(testFixturePath("geometry-5.3.blend"))
    let index     = nodeNamed(ref scene, "Bent")
    let worlds    = scene.worldTransforms()
    let mesh      = ref scene.meshes[scene.nodes[index].mesh]
    let primitive = ref mesh.primitives[0]
    let skin      = ref scene.skins[scene.nodes[index].skin]
    Swag.require(primitive.targets.count == 1 and Math.abs(scene.nodes[index].weights[0] - 0.5) < 1e-5)
    Swag.require(primitive.triangleCount() == 32)

    var posed: Array!{Vector3}
    for position, vertex in primitive.positions
    {
        let moved = position + primitive.targets[0].positions[vertex] * 0.5
        var result: Vector3
        for set in primitive.influences
        {
            let weights = set.weights[vertex]
            for weight, slot in [weights.x, weights.y, weights.z, weights.w] where weight > 0
            {
                let joint  = set.joints[vertex * 4 + slot]
                let matrix = skin.inverseBindMatrices[joint].multiplied(worlds[skin.joints[joint]])
                result += matrix.transformPoint(moved) * weight
            }
        }

        posed.add(result)
    }

    var turned = false
    for reference in BentPoints.count / 3
    {
        let at = reference * 3
        let point = Vector3{BentPoints[at], BentPoints[at + 1], BentPoints[at + 2]}
        Swag.require(isAmong(posed.toSlice(), point, 0.032))
        turned = turned or point.y < -0.25
    }

    Swag.require(turned)
}

// Loose edges and vertices become marks, and curves without a surface become lines.
#test
{
    let scene = expect Scene.load(testFixturePath("geometry-5.3.blend"))
    Swag.require(markCount(ref scene, "Wire", .Lines) == 2 and markCount(ref scene, "Wire", .Points) == 1)
    Swag.require(markCount(ref scene, "Cloud", .Points) == 3)
    Swag.require(markCount(ref scene, "Tail", .Lines) == 1 and markCount(ref scene, "Tail", .Points) == 1)
    Swag.require(scene.meshes[scene.nodes[nodeNamed(ref scene, "Tail")].mesh].primitives[0].triangleCount() == 1)
    Swag.require(markCount(ref scene, "Arc", .Lines) == 12 and markCount(ref scene, "Ring", .Lines) == 4)
    Swag.require(markCount(ref scene, "Nurbs", .Lines) == 5 and markCount(ref scene, "Loop", .Lines) == 16)
    requirePoints(ref scene, "Arc", ArcPoints)
    requirePoints(ref scene, "Ring", RingPoints)
    requirePoints(ref scene, "Nurbs", NurbsPoints)
    requirePoints(ref scene, "Loop", LoopPoints)
}

// Bevels with their caps, and an extrusion.
#test
{
    let scene = expect Scene.load(testFixturePath("geometry-5.3.blend"))
    requireBox(ref scene, "Pipe", 204, {-0.1414, -0.2, -13.2}, {2.1414, 0.2, -11.8586})
    requireBox(ref scene, "Cable", 192, {3.693, -0.1, -13.307}, {5.307, 0.1, -11.693})
    requireBox(ref scene, "Ribbon", 4, {8, -0.25, -13}, {9, 0.25, -12})
}

// Vertex parents and Follow Path constraints, fixed and timed.
#test
{
    let scene = expect Scene.load(testFixturePath("geometry-5.3.blend"))
    requirePlacement(ref scene, "Pin", {1.3321, 4.55, -18.9321}, {2.0392, 4.55, -19.6392}, {0.6249, 4.55, -19.6392})
    requirePlacement(ref scene, "Car", {2.0108, 0, -22.907}, {3.0108, 0, -22.907}, {2.0108, 0, -23.907})
    requirePlacement(ref scene, "Cart", {2.8752, 0, -23.693}, {3.8752, 0, -23.693}, {2.8752, 0, -24.693})
}

// What the import does not draw is named.
#test
{
    let scene = expect Scene.load(testFixturePath("geometry-5.3.blend"))
    Swag.require(scene.ignoredExtensions.count == 2)
    var notices = 0_u64
    for notice in scene.ignoredExtensions
    {
        if notice == "Blender surfaces, texts and metaballs (convert them to meshes before saving)" or
           notice == "Blender Mirror modifier (apply it before saving)"
        {
            notices += 1
        }
    }

    Swag.require(notices == 2)
}
