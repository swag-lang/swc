#global private

using Core, Core.Math

func areaOf(positions: [..] const Vector3, indices: [..] const u32)->f32
{
    var result = 0_f32
    for triangle in indices.count / 3
    {
        let a = positions[indices[triangle * 3]]
        let b = positions[indices[triangle * 3 + 1]]
        let c = positions[indices[triangle * 3 + 2]]
        result += (b - a).cross(c - a).length() * 0.5
    }

    return result
}

// Builds `count` separate leaflets of two triangles each, on a gently curved frond.
func frondOf(count: u32)->Primitive
{
    const Row  = 64_u32
    const Size = 0.01_f32
    var result: Primitive
    var coords: Array!{Vector2}
    for leaf in count
    {
        let x      = cast(f32, leaf % Row) * Size * 1.5
        let z      = cast(f32, leaf / Row) * Size * 1.5
        let first  = cast(u32, result.positions.count)
        let corner = Vector3{x, Math.sin(x * 2) * 0.2, z}
        for offset in [Vector3{0, 0, 0}, {Size, 0, 0}, {Size, 0, Size}, {0, 0, Size}]
        {
            result.positions.add(corner + offset)
            coords.add({x, z})
        }

        result.indices.add([first, first + 2, first + 1, first, first + 3, first + 2])
    }

    result.texCoordSets.add(coords)
    return result
}

// Resampled leaves keep their area and stay where they were, down to a single rectangle.
#test
{
    let frond = frondOf(2048)
    var surface: AggregateSurface
    for triangle in frond.indices.count / 3
    {
        let a = frond.indices[triangle * 3]
        let b = frond.indices[triangle * 3 + 1]
        let c = frond.indices[triangle * 3 + 2]
        surface.add([frond.positions[a], frond.positions[b], frond.positions[c]], [a, b, c])
    }

    surface.add([{1, 1, 1}, {1, 1, 1}, {2, 2, 2}], [0, 0, 0])
    Swag.require(surface.count() == frond.indices.count / 3, "a triangle without area is kept")

    var error = 0_f32
    for target in [2048_u64, 1024, 256]
    {
        let reduced = surface.resampled(target, 1)
        Swag.require(reduced.surface.count() <= target and reduced.surface.count() >= target * 9 / 10)
        Swag.require(reduced.surface.area > surface.area * 0.95 and reduced.surface.area < surface.area * 1.05, "the leaves lose area")
        Swag.require(reduced.error > error, "a coarser surface has no larger error")
        error = reduced.error
        for corner in reduced.surface.corners
        {
            Swag.require(corner.x > -0.05 and
                         corner.x < 1.05 and
                         corner.z > -0.05 and
                         corner.z < 0.53 and
                         Math.abs(corner.y) < 0.25)
        }
    }

    Swag.require(surface.resampled(2, 1).surface.count() == 2)
    Swag.require(surface.resampled(surface.count(), 1).error == 0, "a surface under its target changes")
}

// Every level of a hierarchy of separate leaves covers what the leaves do, and its clusters merge
// down to a small root though they share no edge (std.prism.geometry.112).
#test
{
    let shape   = frondOf(16384)
    let full    = areaOf(shape.positions.toSlice(), shape.indices.toSlice())
    let streams = GeometryStreams.build(ref shape)
    let dag     = MeshPageCook.build(ref shape, geometryHead(ref shape, streams), streams.view(shape.indices.toSlice()))
    let cooked  = expect ClusterLevel.cook(dag)
    Swag.require(cooked.levels.count >= 3)
    for level in cooked.levels
    {
        let merged = expect geometryOf(level.toSlice())
        var positions: Array!{Vector3}
        for vertex in merged.view.vertices
        {
            positions.add(vertex.position)
        }

        let area = areaOf(positions.toSlice(), merged.view.indices)
        Swag.require(area > full * 0.9 and area < full * 1.2, "a level loses or inflates the leaves")
    }

    let root      = dag.groups.back()
    var triangles = 0_u32
    for child in root.firstChild until root.firstChild + root.childCount
    {
        triangles += dag.clusters[child].indexCount / 3
    }

    Swag.require(triangles <= 4 * MeshPageCook.ClusterTriangles, "the hierarchy stalls far from its root")
}

// A frond on one stem is mostly border though it is one piece; a sheet is not.
#test
{
    var positions:   Array!{Vector3}
    var sheet, comb: Array!{u32}
    const Side = 17_u32
    for index in Side * Side
    {
        positions.add({cast(f32, index % Side), 0, cast(f32, index / Side)})
    }

    for row in Side - 1
    {
        for column in Side - 1
        {
            let first = row * Side + column
            sheet.add([first, first + Side, first + 1, first + 1, first + Side, first + Side + 1])
            if row % 2 == 0
            {
                comb.add([first, first + Side, first + 1])
            }
        }
    }

    var locked: Array!{bool}
    locked.resize(positions.count)
    Swag.require(not MeshSimplifier.createUnique(positions.toSlice(), sheet.toSlice(), locked.toSlice()).isMostlyBorder())
    Swag.require(MeshSimplifier.createUnique(positions.toSlice(), comb.toSlice(), locked.toSlice()).isMostlyBorder())
}

// The two sides of a flat twig hide each other: a rectangle that stands for both covers one of
// them, while the same triangles side by side keep their whole area.
#test
{
    for gap in [0_f32, 4]
    {
        var surface: AggregateSurface
        for side in 2_u32
        {
            let x = cast(f32, side) * gap
            let a = Vector3{x, 0, 0}
            let b = Vector3{x + 4, 0, 0}
            let c = Vector3{x + 4, 0, 1}
            let d = Vector3{x, 0, 1}
            surface.add([a, side ? b : c, side ? c : b], [0, 1, 2])
            surface.add([a, side ? c : d, side ? d : c], [0, 2, 3])
        }

        let reduced = surface.resampled(2, 1)
        let wanted  = gap ? 8_f32 : 4_f32
        Swag.require(reduced.surface.count() == 2 and Math.abs(reduced.surface.area - wanted) < 0.1)
        Swag.require(Math.abs(reduced.visible - wanted / 8) < 0.01)
    }
}

// The vertex numbers of a file change nothing to the hierarchy: the same surface with its vertices
// in another order cooks the same groups.
#test
{
    let shape = frondOf(4096)
    var other = shape
    const Step = 7919_u64
    let count = shape.positions.count
    for vertex in count
    {
        let place = vertex * Step % count
        other.positions[place]       = shape.positions[vertex]
        other.texCoordSets[0][place] = shape.texCoordSets[0][vertex]
    }

    for ref index in other.indices
    {
        deref index = cast(u32, cast(u64, deref index) * Step % count)
    }

    let streams = GeometryStreams.build(ref shape)
    let first   = MeshPageCook.build(ref shape, geometryHead(ref shape, streams), streams.view(shape.indices.toSlice()))
    let moved   = GeometryStreams.build(ref other)
    let second  = MeshPageCook.build(ref other, geometryHead(ref other, moved), moved.view(other.indices.toSlice()))
    Swag.require(first.groups.count == second.groups.count and first.clusters.count == second.clusters.count)
    for group, number in first.groups
    {
        Swag.require(group.childCount == second.groups[number].childCount and group.error == second.groups[number].error)
    }
}
