#global private

using Core, Core.Math

// Returns the positions of the vertices of one cooked level.
func levelPositions(cooked: CookedMesh, level: u64)->Array!{Vector3}
{
    var result: #returntype
    let geometry = expect geometryOf(cooked.levels[level].toSlice())
    for vertex in geometry.view.vertices
    {
        result.add(vertex.position)
    }

    return result
}

// Returns the farthest the `samples` lie from the surface of `surfaceIndices`, over every `stride`th vertex.
func deviation(samples: [..] const Vector3, surface: [..] const Vector3, surfaceIndices: [..] const u32, stride: u64)->f32
{
    var worst = 0_f32
    var index = 0_u64
    while index < samples.count
    {
        worst = Math.max(worst, distanceToSurface(samples[index], surface, surfaceIndices))
        index += stride
    }

    return worst
}

// The levels of a turned piece, a base, a stem and a head, are good approximations of level zero:
// the surface of each lies within the error the cook reports from the surface of level zero and
// the other way round, whichever level the screen picks from that error, and the levels keep the
// piece closed and growing coarser.
#test
{
    var primitive = lathePrimitive(48)
    let cooked    = MeshCook.cook(ref primitive)
    Swag.require(cooked.levels.count >= 4, "the cook of a turned piece made too few levels")

    let reference  = levelPositions(cooked, 0)
    let zero       = expect geometryOf(cooked.levels[0].toSlice())
    var worstRatio = 0_f32
    for level in 1 until cooked.levels.count
    {
        let positions = levelPositions(cooked, level)
        let geometry  = expect geometryOf(cooked.levels[level].toSlice())
        let reported  = cooked.infos[level].error
        let inside    = deviation(positions.toSlice(), reference.toSlice(), zero.view.indices, 7)
        let outside   = deviation(reference.toSlice(), positions.toSlice(), geometry.view.indices, 11)
        let measured  = Math.max(inside, outside)
        let ratio     = reported > 0 ? measured / reported : 0
        worstRatio = Math.max(worstRatio, ratio)
        Console.printf("lod % : % triangles, reported error %, measured %, %\n", level, cooked.infos[level].indexCount / 3, reported, measured, ratio)
    }

    Swag.require(worstRatio <= 1.15, "a level lies farther from level zero than the error the cook reports")
}

// Every run must use the same scaled norm and sampling stride as the direct scan.
// Tiny and large coordinates also exercise underflow and overflow of the squared norm.
#test
{
    for scale in [1e-20_f32, 1_f32, 1e20_f32]
    {
        var surface: Array!{Vector3}
        var indices: Array!{u32}
        for cell in 1025
        {
            let x = cast(f32, cell % 41) * scale
            let y = cast(f32, cell / 41) * scale
            let a = cast(u32, surface.count)
            let vertices: [3] Vector3 = [{x, y}, {x: x + scale, y}, {x, y: y + scale}]
            surface.add(vertices)
            indices.add([a, a + 1, a + 2])
        }

        var points: Array!{Vector3}
        for index in 139
        {
            let x = (cast(f32, (index * 17) % 46) + 0.125) * scale
            let y = (cast(f32, (index * 13) % 27) + 0.375) * scale
            points.add({x, y, z: 0.03125 * scale})
        }

        for triangles in [1023_u64, 1024, 1025]
        {
            let cut      = indices.toSlice()[0 until triangles * 3]
            let expected = deviation(points.toSlice(), surface.toSlice(), cut, 2)
            let actual   = sampledDeviation(points.toSlice(), surface.toSlice(), cut, 64)
            Swag.require(cast #bit(u32, actual) == cast #bit(u32, expected))
        }
    }
}
