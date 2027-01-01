#global #[Swag.StrictSafety]
#global internal
#global #[Swag.StrictFloat]
#global namespace Viewers.Model.Unreal

using Core, Core.Math

private const CornerTolerance          = 0.00002_f32
private const MaximumCornerComparisons = 4_000_000
private const MaximumCornerPairs       = 262_144
private const EdgeLengthScale          = 10

struct LightmapIsland
{
    min, max: Vector2
    density:  Vector2
    area:     f32
    edges:    f32     // Length of the triangle edges in the source coordinates.
    first:    u32
    count:    u32
    id:       u32
    joins:    [4] s32 = [-1, -1, -1, -1]
}

struct LightmapIslands
{
    islands:     Array!{LightmapIsland}
    triangles:   Array!{u32}
    coordinates: Array!{Vector2}
}

private struct LightmapSeams
{
    winner:     Array!{s32}
    candidates: Array!{u64}
    uncertain:  bool
}

private struct ChartCorner
{
    projection: f32
    index:      u32
}

func findLightmapIslands(mesh: LightmapChartInput, normals: [..] const Vector3, settings: LightmapLayoutSettings)->LightmapIslands
{
    var result: LightmapIslands
    let count = mesh.triangles.count / 3
    if not count or mesh.triangles.count % 3 or mesh.vertices.count != mesh.coordinates.count
    {
        return {}
    }

    var positions:     Array!{Vector3}
    var cornerNormals: Array!{Vector3}
    var candidates:    Array!{ChartCorner}
    positions.reserve(mesh.triangles.count)
    cornerNormals.reserve(mesh.triangles.count)
    candidates.reserve(mesh.triangles.count)
    result.coordinates.reserve(mesh.triangles.count)
    for index, corner in mesh.triangles
    {
        if index >= mesh.vertices.count or mesh.vertices[index] >= mesh.positions.count
        {
            return {}
        }

        let p  = mesh.positions[mesh.vertices[index]]
        let uv = mesh.coordinates[index]
        if not p.isFinite() or not uv.isFinite()
        {
            return {}
        }

        positions.add(p)
        result.coordinates.add(uv)
        cornerNormals.add(index < normals.count ? normals[index] : Vector3.Zero)
        candidates.add({0.30 * p.x + 0.33 * p.y + 0.37 * p.z, cast(u32, corner)})
    }

    var signs:   Array!{f32}
    var parents: Array!{u32}
    for t in count
    {
        let end     = t * 3
        let uv      = result.coordinates[end]
        let a       = result.coordinates[end + 1] - uv
        let b       = result.coordinates[end + 2] - uv
        let winding = atlasCross(a, b) * 0.5
        if not Math.isFinite(winding)
        {
            return {}
        }

        signs.add(winding)
        parents.add(cast(u32, t))
    }

    var pairs: Array!{u64}
    if not collectChartPairs(ref candidates, positions.toSlice(), settings.removeDegenerates, ref pairs)
    {
        return {}
    }

    var seams: LightmapSeams
    seams.winner.resize(mesh.triangles.count)
    Slice.fill(seams.winner.toSlice(), -1_s32)
    connectLightmapEdges(ref result, positions.toSlice(), cornerNormals.toSlice(), signs.toSlice(), pairs.toSlice(), parents.toSlice(), ref seams, settings.recomputeNormals)

    var roots: Array!{u64}
    for t in count
    {
        roots.add((cast(u64, findChartRoot(parents.toSlice(), cast(u32, t))) << 32) | t)
    }

    orderLightmapKeys(roots.toSlice())
    var islandIds: Array!{u32}
    islandIds.resize(count)
    var previous = Swag.U32.Max
    for key in roots
    {
        let root = cast(u32, key >> 32)
        if root != previous
        {
            result.islands.add({min: {Swag.F32.Max, Swag.F32.Max}, max: {-Swag.F32.Max, -Swag.F32.Max},
                                first: cast(u32, result.triangles.count), id: cast(u32, result.islands.count)})
            previous = root
        }

        let t     = cast(u32, key & 0xFFFF_FFFF)
        let chart = result.islands.backPtr()
        islandIds[t] = chart.id
        chart.count  += 1
        measureIslandTriangle(chart, positions.toSlice(), result.coordinates.toSlice(), t, signs[t], settings.version)
        result.triangles.add(t)
    }

    if seams.uncertain
    {
        // Missing normals can change which candidate claims an edge. If no candidate
        // can pass the chart-border test, those normal-dependent choices are immaterial.
        for candidate in seams.candidates
        {
            let a = cast(u32, candidate >> 32)
            let b = cast(u32, candidate & 0xFFFF_FFFF)
            if lightmapJoinSides(ref result, islandIds.toSlice(), signs.toSlice(), a, b)
            {
                return {}
            }
        }
    }

    recordChartJoins(ref result, islandIds.toSlice(), signs.toSlice(), seams.winner.toSlice())
    mergeLightmapIslands(ref result, settings.version)
    return #move result
}

private func collectChartPairs(candidates: *Array!{ChartCorner}, positions: [..] const Vector3, removeDegenerates: bool, pairs: *Array!{u64})->bool
{
    candidates.sort(func(a, b) => a.projection <=> b.projection)
    let threshold = removeDegenerates ? CornerTolerance : 0
    var tests     = 0
    for corner, i in deref candidates
    {
        for j in i + 1 until candidates.count
        {
            let other = candidates[j]
            if other.projection - corner.projection > threshold
            {
                break
            }

            tests += 1
            if tests > MaximumCornerComparisons or pairs.count >= MaximumCornerPairs
            {
                return false
            }

            if chartVectorClose(positions[corner.index] - positions[other.index], threshold)
            {
                let a = Math.min(corner.index, other.index)
                let b = Math.max(corner.index, other.index)
                pairs.add((cast(u64, a) << 32) | b)
            }
        }
    }

    pairs.sort()
    return true
}

private func connectLightmapEdges(charts: *LightmapIslands, positions, normals: [..] const Vector3, signs: [..] const f32, pairs: [..] const u64, parents: [..] u32, seams: *LightmapSeams, recomputeNormals: bool)
{
    for pair in pairs
    {
        let a        = cast(u32, pair >> 32)
        let b        = cast(u32, pair & 0xFFFF_FFFF)
        let forwardA = nextChartCorner(a)
        let forwardB = nextChartCorner(b)
        let backA    = nextChartCorner(forwardA)
        let backB    = nextChartCorner(forwardB)
        let crosses  = chartVectorClose(positions[backA] - positions[forwardB], CornerTolerance)
        if not crosses and not chartVectorClose(positions[forwardA] - positions[backB], CornerTolerance)
        {
            continue
        }

        let endA        = crosses ? backA : forwardA
        let endB        = crosses ? forwardB : backB
        let uv          = charts.coordinates.toSlice()
        let sameWinding = signs[a / 3] * signs[b / 3] >= 0
        if sameWinding and chartUvClose(uv[a] - uv[b]) and chartUvClose(uv[endA] - uv[endB])
        {
            let rootA = findChartRoot(parents, a / 3)
            let rootB = findChartRoot(parents, b / 3)
            parents[Math.min(rootA, rootB)] = Math.max(rootA, rootB)
            continue
        }

        let edgeA = crosses ? backA : a
        let edgeB = crosses ? b : backB
        if not chartUvClose((uv[endA] - uv[a]) - (uv[endB] - uv[b]))
        {
            continue
        }

        let unknown = recomputeNormals or
                      chartVectorClose(normals[a], 0.0001) or
                      chartVectorClose(normals[b], 0.0001) or
                      chartVectorClose(normals[endA], 0.0001) or
                      chartVectorClose(normals[endB], 0.0001)
        if unknown or
           (chartVectorClose(normals[a] - normals[b], CornerTolerance) and
            chartVectorClose(normals[endA] - normals[endB], CornerTolerance))
        {
            seams.candidates.add((cast(u64, Math.min(edgeA, edgeB)) << 32) | Math.max(edgeA, edgeB))
            seams.uncertain = seams.uncertain or unknown
            if not unknown and seams.winner[edgeA] < 0 and seams.winner[edgeB] < 0
            {
                seams.winner[edgeA] = cast(s32, edgeB)
                seams.winner[edgeB] = cast(s32, edgeA)
            }
        }
    }
}

private func nextChartCorner(index: u32)->u32 => index / 3 * 3 + (index + 1) % 3

private func chartVectorClose(value: Vector3, threshold: f32)->bool
{
    return Math.abs(value.x) <= threshold and
           Math.abs(value.y) <= threshold and
           Math.abs(value.z) <= threshold
}

private func chartUvClose(value: Vector2)->bool
{
    return Math.abs(value.x) <= CornerTolerance and Math.abs(value.y) <= CornerTolerance
}

private func findChartRoot(parents: [..] u32, index: u32)->u32
{
    var root = index
    while parents[root] != root
    {
        parents[root] = parents[parents[root]]
        root = parents[root]
    }

    return root
}

private func measureIslandTriangle(chart: *LightmapIsland, positions: [..] const Vector3, coords: [..] const Vector2, t: u32, signedArea: f32, version: s32)
{
    let index = t * 3
    for uv in coords[index until index + 3]
    {
        chart.min = {Math.min(chart.min.x, uv.x), Math.min(chart.min.y, uv.y)}
        chart.max = {Math.max(chart.max.x, uv.x), Math.max(chart.max.y, uv.y)}
    }

    let u = coords[index + 1] - coords[index]
    let v = coords[index + 2] - coords[index]
    let a = positions[index + 1] - positions[index]
    let b = positions[index + 2] - positions[index]
    chart.area += Math.abs(signedArea)
    if version >= EdgeLengthScale
    {
        let w      = coords[index + 2] - coords[index + 1]
        let c      = positions[index + 2] - positions[index + 1]
        let length = atlasVectorLength(a) + atlasVectorLength(b) + atlasVectorLength(c)
        chart.density += {length, length}
        chart.edges   += atlasPlanarLength(u) + atlasPlanarLength(v) + atlasPlanarLength(w)
        return
    }

    chart.density += {atlasVectorLength(atlasScaledDifference(a, b, v.y, u.y)), atlasVectorLength(atlasScaledDifference(b, a, u.x, v.x))}
}

private func pickAxis(value: Vector2, axis: u32)->f32 => axis == 0 ? value.x : value.y

private func recordChartJoins(charts: *LightmapIslands, islandIds: [..] const u32, signs: [..] const f32, seams: [..] const s32)
{
    for t in charts.triangles
    {
        for k in 3
        {
            let a     = t * 3 + cast(u32, k)
            let other = seams[a]
            if other < 0 or cast(u32, other) / 3 <= t
            {
                continue
            }

            let b         = cast(u32, other)
            let sides     = lightmapJoinSides(charts, islandIds, signs, a, b)
            let primary   = islandIds[t]
            let secondary = islandIds[b / 3]
            let chart     = ref charts.islands[primary]
            let neighbor  = ref charts.islands[secondary]
            for i in 4
            {
                let side     = cast(u32, i)
                let opposite = side ^ 1
                if (sides & (1_u32 << side)) and chart.joins[side] < 0 and neighbor.joins[opposite] < 0
                {
                    chart.joins[side]        = cast(s32, secondary)
                    neighbor.joins[opposite] = cast(s32, primary)
                    break
                }
            }
        }
    }
}

private func lightmapJoinSides(charts: *const LightmapIslands, islandIds: [..] const u32, signs: [..] const f32, a, b: u32)->u32
{
    if a / 3 == b / 3 or signs[a / 3] * signs[b / 3] < 0
    {
        return 0
    }

    let chart    = ref charts.islands[islandIds[a / 3]]
    let neighbor = ref charts.islands[islandIds[b / 3]]
    let u        = charts.coordinates[a]
    let v        = charts.coordinates[b]
    let edge     = charts.coordinates[nextChartCorner(a)] - u
    let shift    = u - charts.coordinates[nextChartCorner(b)]
    let sizeA    = (chart.max - chart.min) * 0.5
    let sizeB    = (neighbor.max - neighbor.min) * 0.5
    let offset   = (chart.min + chart.max) * 0.5 - ((neighbor.min + neighbor.max) * 0.5 + shift)
    var result   = 0_u32
    for side in 4
    {
        let axis       = cast(u32, side / 2)
        let rightOrTop = (side & 1) != 0
        let borderA    = rightOrTop ? chart.max : chart.min

        // The UE4.26 seam search checks both edges against the first chart.
        let borderB    = rightOrTop ? chart.min : chart.max
        let separation = sizeA + sizeB + offset * (rightOrTop ? 1_f32 : -1_f32)
        if Math.abs(pickAxis(edge, axis)) < CornerTolerance and
           Math.abs(pickAxis(u - borderA, axis)) < CornerTolerance and
           Math.abs(pickAxis(v - borderB, axis)) < CornerTolerance and
           Math.abs(pickAxis(offset, axis ^ 1)) < CornerTolerance and
           Math.abs(pickAxis(sizeA - sizeB, axis ^ 1)) < CornerTolerance and
           Math.abs(pickAxis(separation, axis)) < CornerTolerance
        {
            result |= 1_u32 << side
        }
    }

    return result
}

private func mergeLightmapIslands(charts: *LightmapIslands, version: s32)
{
    // Break loops in the editor's chart order before joining either axis.
    for axisIndex in 2
    {
        let forward = axisIndex * 2 + 1
        for ref island, i in charts.islands
        {
            var next = island.joins[forward]
            while next >= 0
            {
                let chart = ref charts.islands[next]
                if chart.joins[forward] == cast(s32, i)
                {
                    island.joins[forward ^ 1] = -1
                    chart.joins[forward]      = -1
                    break
                }

                next = chart.joins[forward]
            }
        }
    }

    for axisIndex in 2
    {
        let axis = cast(u32, axisIndex)
        let side = axis * 2
        var joined: Array!{u32}
        joined.reserve(charts.triangles.count)
        for ref island in charts.islands where island.count and island.joins[side] < 0
        {
            let first = cast(u32, joined.count)
            joined.add(charts.triangles.toSlice()[island.first until island.first + island.count])
            while island.joins[side + 1] >= 0
            {
                let neighbor = ref charts.islands[island.joins[side + 1]]
                let span     = island.max - island.min
                let extra    = neighbor.max - neighbor.min
                var shift    = island.min - neighbor.min
                if axis == 0
                {
                    shift.x      += span.x
                    island.max.x += extra.x
                    if version >= 4
                    {
                        island.max.y = Math.max(island.max.y, island.min.y + extra.y)
                    }
                }
                else
                {
                    shift.y      += span.y
                    island.max.y += extra.y
                    if version >= 4
                    {
                        island.max.x = Math.max(island.max.x, island.min.x + extra.x)
                    }
                }

                for t in charts.triangles.toSlice()[neighbor.first until neighbor.first + neighbor.count]
                {
                    joined.add(t)
                    for k in 3
                    {
                        charts.coordinates[t * 3 + k] += shift
                    }
                }

                island.joins[side + 1] = neighbor.joins[side + 1]
                island.area            += neighbor.area
                island.edges           += neighbor.edges
                island.density         += neighbor.density
                neighbor.count         = 0
                disconnectChartSide(charts, neighbor, side ^ 2)
                disconnectChartSide(charts, neighbor, side ^ 3)
            }

            island.first = first
            island.count = cast(u32, joined.count) - first
        }

        charts.triangles = #move joined
    }

    var i = 0_u64
    while i < charts.islands.count
    {
        let island = ref charts.islands[i]
        if not island.count
        {
            charts.islands.removeAt(i)
            continue
        }

        if version < EdgeLengthScale
        {
            island.density *= 1 / Math.max(island.area, 1e-8)
        }
        else
        {
            let scale = island.edges < 1e-8 ? 1_f32 : island.density.x / island.edges
            island.density = {scale, scale}
        }

        i += 1
    }
}

private func disconnectChartSide(charts: *LightmapIslands, chart: *LightmapIsland, side: u32)
{
    let previous = chart.joins[side]
    if previous >= 0
    {
        charts.islands[previous].joins[side ^ 1] = -1
        chart.joins[side] = -1
    }
}

// The editor measures these derivatives with a binary32 sum of squares.
func atlasVectorLength(value: Vector3)->f32
{
    return Math.sqrt((value.x * value.x + value.y * value.y) + value.z * value.z)
}

private func atlasPlanarLength(value: Vector2)->f32 => Math.sqrt(value.x * value.x + value.y * value.y)

#[Swag.Inline]
func atlasCross(a, b: Vector2)->f32 => a.x * b.y - a.y * b.x

private func atlasScaledDifference(a, b: Vector3, u, v: f32)->Vector3
{
    return {a.x * u - b.x * v, a.y * u - b.y * v, a.z * u - b.z * v}
}
