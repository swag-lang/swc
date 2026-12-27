#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math

// Layout versions with a two-axis segment search use its coverage-based stopping rule.
private const SegmentSearchOnBothAxes = 8
private const BestRectanglePlacement  = 9
private const MaximumLayoutResolution = 2048
private const MaximumChartTriangles   = 4096
private const PixelSubdivisions       = 16
private const OverlappingCorner       = 0.00002_f32
private const MaximumRasterTests      = 64_000_000_u64

struct LightmapChartInput
{
    positions:   [..] const Vector3
    vertices:    [..] const u32
    triangles:   [..] const u32
    coordinates: [..] const Vector2
}

private struct LightmapChart
{
    min, max:     Vector2
    texelDensity: Vector2
    area:         f32
}

// The editor rebuilds each polygon's triangle list in triangle ID order. It then
// sorts triangles by chart without preserving the order of equal keys. Retain
// that permutation for the f32 area and density sums of a single chart.
func singleChartTriangleOrder(triangles: [..] const u32, polygons: [..] const u32)->Array!{u32}
{
    if polygons.count > MaximumChartTriangles or polygons.count * 3 != triangles.count
    {
        return {}
    }

    var ids: Array!{u64}
    ids.reserve(polygons.count)
    for polygon, id in polygons
    {
        ids.add((cast(u64, polygon) << 32) | id)
    }

    ids.sort()
    var count = ids.count
    if count > 1
    {
        let depth = cast(u32, Math.log(cast(f32, count)) * 2)
        for depth where count > 8
        {
            swap(ref ids[0], ref ids[count / 2])
            swap(ref ids[0], ref ids[count - 1])
            count -= 1
        }

        // Both tail selection and the heap fallback rotate equal keys left by one.
        let first = ids[0]
        for i in count - 1
        {
            ids[i] = ids[i + 1]
        }

        ids[count - 1] = first
    }

    var result: Array!{u32}
    result.reserve(triangles.count)
    for id in ids
    {
        let triangle = (id & 0xFFFF_FFFF) * 3
        result.add(triangles[triangle until triangle + 3])
    }

    return #move result
}

// Replays the empty-atlas case of the UE4 layout. Only a connected source chart
// with continuous coordinates along its shared edges is eligible.
func repackSingleLightmapChart(mesh: LightmapChartInput, settings: LightmapLayoutSettings)->Array!{Vector2}
{
    if settings.version < SegmentSearchOnBothAxes or
       settings.version > BestRectanglePlacement or
       settings.resolution <= 2 or
       settings.resolution > MaximumLayoutResolution or
       not mesh.triangles.count or
       mesh.triangles.count > MaximumChartTriangles * 3 or
       mesh.triangles.count % 3 or
       mesh.vertices.count != mesh.coordinates.count
    {
        return {}
    }

    let chart = measureLightmapChart(mesh)
    if chart.area <= 0 or not hasSingleLightmapChart(mesh)
    {
        return {}
    }

    let resolution = settings.resolution - 2
    let worldArea  = chart.area * chart.texelDensity.x * chart.texelDensity.y
    if not Math.isFinite(worldArea) or worldArea <= 0
    {
        return {}
    }

    let pixels = cast(f32, resolution)
    let upper  = pixels * Math.sqrt(1 / worldArea)
    var lower  = pixels * Math.sqrt(0.5 / worldArea)
    var scale  = chartScale(chart, pixels, worldArea, lower)
    var raster: Array!{u8}
    raster.resize(cast(u64, resolution) * resolution)
    var budget   = MaximumRasterTests
    var coverage = chartCoverage(mesh, chart, scale, resolution, raster.toSlice(), ref budget)
    if coverage < 0
    {
        return {}
    }

    let total = pixels * pixels
    for 6
    {
        lower = (lower + upper) * 0.5
        scale = chartScale(chart, pixels, worldArea, lower)
        let next = chartCoverage(mesh, chart, scale, resolution, raster.toSlice(), ref budget)
        if next < 0
        {
            return {}
        }

        if 100 * Math.abs(cast(f32, next) / total - cast(f32, coverage) / total) <= 1
        {
            break
        }

        coverage = next
    }

    let invPixels = 1 / pixels
    let bias      = (Vector2{0.5, 0.5} - chart.min * scale) * invPixels
    scale *= invPixels
    var output: Array!{Vector2}
    output.reserve(mesh.coordinates.count)
    for uv in mesh.coordinates
    {
        let packed = uv * scale + bias
        if not packed.isFinite() or
           packed.x < -1e-5 or
           packed.y < -1e-5 or
           packed.x > 1.00001 or
           packed.y > 1.00001
        {
            return {}
        }

        output.add(packed)
    }

    return #move output
}

private func measureLightmapChart(mesh: LightmapChartInput)->LightmapChart
{
    var chart = LightmapChart{min: {Swag.F32.Max, Swag.F32.Max}, max: {-Swag.F32.Max, -Swag.F32.Max}}
    for triangle in mesh.triangles.count / 3
    {
        var uv:       [3] Vector2
        var position: [3] Vector3
        for corner in 3
        {
            let index = mesh.triangles[triangle * 3 + corner]
            if index >= mesh.vertices.count or mesh.vertices[index] >= mesh.positions.count
            {
                return {}
            }

            uv[corner]       = mesh.coordinates[index]
            position[corner] = mesh.positions[mesh.vertices[index]]
            if not Math.isFinite(uv[corner].x) or
               not Math.isFinite(uv[corner].y) or
               not position[corner].isFinite()
            {
                return {}
            }

            chart.min = {Math.min(chart.min.x, uv[corner].x), Math.min(chart.min.y, uv[corner].y)}
            chart.max = {Math.max(chart.max.x, uv[corner].x), Math.max(chart.max.y, uv[corner].y)}
        }

        let u    = uv[1] - uv[0]
        let v    = uv[2] - uv[0]
        let a    = position[1] - position[0]
        let b    = position[2] - position[0]
        let area = Math.abs(u.x * v.y - u.y * v.x) * 0.5
        let geometricArea = a.cross(b).lengthSquared()
        if not Math.isFinite(area) or
           area <= 0 or
           not Math.isFinite(geometricArea) or
           geometricArea <= OverlappingCorner
        {
            return {}
        }

        chart.area         += area
        chart.texelDensity += {(a * v.y - b * u.y).length(), (b * u.x - a * v.x).length()}
    }

    if chart.area > 0
    {
        chart.texelDensity *= 1 / Math.max(chart.area, 1e-8)
    }

    return chart
}

private func hasSingleLightmapChart(mesh: LightmapChartInput)->bool
{
    let triangleCount = mesh.triangles.count / 3
    var roots:  Array!{u32}
    var wedges: Array!{u32}
    var edges:  HashTable!{u64, u32}
    roots.reserve(triangleCount)
    wedges.resize(mesh.positions.count)
    for triangle in triangleCount
    {
        let id = cast(u32, triangle)
        roots.add(id)
        let corners         = mesh.triangles[triangle * 3 until triangle * 3 + 3]
        let uv0             = mesh.coordinates[corners[0]]
        let a               = mesh.coordinates[corners[1]] - uv0
        let b               = mesh.coordinates[corners[2]] - uv0
        let positiveWinding = a.x * b.y > a.y * b.x
        for corner in 3
        {
            let wedge  = corners[corner]
            let vertex = mesh.vertices[wedge]
            let other  = mesh.vertices[corners[(corner + 1) % 3]]
            let stored = wedges[vertex]
            if vertex == other or (stored and mesh.coordinates[stored - 1] != mesh.coordinates[wedge])
            {
                return false
            }

            wedges[vertex] = wedge + 1
            let key = (cast(u64, vertex) << 32) | other
            if edges.tryFind(key)
            {
                return false     // Repeated directed edges are ambiguous.
            }

            let reverse = (cast(u64, other) << 32) | vertex
            if let neighbor = edges.tryFind(reverse)
            {
                let prior = neighbor.value / 2
                if positiveWinding != ((neighbor.value & 1) != 0)
                {
                    return false
                }

                roots[chartRoot(roots.toSlice(), id)] = chartRoot(roots.toSlice(), prior)
            }

            edges[key] = id * 2 + cast(u32, positiveWinding)
        }
    }

    let first = chartRoot(roots.toSlice(), 0)
    for i in triangleCount where chartRoot(roots.toSlice(), cast(u32, i)) != first
    {
        return false
    }

    return separatedChartVertices(mesh.positions, wedges.toSlice())
}

private func separatedChartVertices(positions: [..] const Vector3, used: [..] const u32)->bool
{
    var ordered: Array!{Vector3}
    for point, i in positions where used[i]
    {
        ordered.add(point)
    }

    ordered.sort(func(a, b) => a.x <=> b.x)
    var tests = 0
    for point, i in ordered
    {
        for j in i + 1 until ordered.count
        {
            let delta = ordered[j] - point
            if delta.x > OverlappingCorner
            {
                break
            }

            tests += 1
            if tests > 1_000_000 or (Math.abs(delta.y) <= OverlappingCorner and Math.abs(delta.z) <= OverlappingCorner)
            {
                // The engine can join translated edges across distinct overlapping vertices.
                return false
            }
        }
    }

    return true
}

private func chartRoot(roots: [..] u32, index: u32)->u32
{
    var result = index
    while roots[result] != result
    {
        roots[result] = roots[roots[result]]
        result        = roots[result]
    }

    return result
}

private func chartScale(chart: LightmapChart, resolution, worldArea, size: f32)->Vector2
{
    let extent = chart.max - chart.min
    let limit  = resolution - 1
    var scale  = chart.texelDensity * size
    if Math.max(extent.x * scale.x, extent.y * scale.y) + 0.01 > limit
    {
        let uniform = limit / Math.max(extent.x, extent.y)
        scale = {uniform, uniform}
    }

    var rebalance = 1_f32
    for 1000
    {
        let scaledExtent = (extent * scale) * rebalance
        let scaled       = scale * rebalance
        let limitX       = scaledExtent.x + 0.01 > limit
        let limitY       = scaledExtent.y + 0.01 > limit
        scale = {limitX ? limit / extent.x : scaled.x, limitY ? limit / extent.y : scaled.y}
        if limitX == limitY
        {
            break
        }

        rebalance = size * Math.sqrt(worldArea / (chart.area * scale.x * scale.y))
        if rebalance < 1.01
        {
            break
        }
    }

    return scale
}

private struct ChartPixel
{
    x, y: s32
}

private struct ChartEdge
{
    dx, dy, constant: s32
}

private func chartCoverage(mesh: LightmapChartInput, chart: LightmapChart, scale: Vector2, width: u32, raster: [..] u8, budget: *u64)->s32
{
    let extent = (chart.max - chart.min) * scale
    if not Math.isFinite(extent.x) or not Math.isFinite(extent.y) or extent.x <= 0 or extent.y <= 0
    {
        return -1
    }

    let maxX = cast(s32, Math.min(cast(f32, width), Math.ceil(extent.x + 1)))
    let maxY = cast(s32, Math.min(cast(f32, width), Math.ceil(extent.y + 1)))
    Slice.fill(raster, 0_u8)
    let bias = Vector2{0.5, 0.5} - chart.min * scale
    for triangle in mesh.triangles.count / 3
    {
        var points: [3] ChartPixel
        var uv:     [3] Vector2
        for corner in 3
        {
            uv[corner] = mesh.coordinates[mesh.triangles[triangle * 3 + corner]] * scale + bias - Vector2{0.5, 0.5}
            if not Math.isFinite(uv[corner].x) or
               not Math.isFinite(uv[corner].y) or
               uv[corner].x < -0.5 or
               uv[corner].y < -0.5 or
               uv[corner].x > cast(f32, width) + 0.5 or
               uv[corner].y > cast(f32, width) + 0.5
            {
                return -1
            }
        }

        let ab = uv[1] - uv[0]
        let ac = uv[2] - uv[0]
        if ab.x * ac.y - ab.y * ac.x > 0
        {
            swap(ref uv[0], ref uv[2])
        }

        for corner in 3
        {
            points[corner] = {cast(s32, uv[corner].x * PixelSubdivisions + 0.5), cast(s32, uv[corner].y * PixelSubdivisions + 0.5)}
        }

        var edges: [3] ChartEdge
        for corner in 3
        {
            let start     = points[corner]
            let end       = points[(corner + 1) % 3]
            let dx        = start.x - end.x
            let dy        = start.y - end.y
            let exclusive = dy > 0 or (dy == 0 and dx <= 0)
            let padding   = (Math.abs(dx) + Math.abs(dy)) * PixelSubdivisions
            edges[corner] = {dx, dy, dy * start.x - dx * start.y + padding - cast(s32, exclusive)}
        }

        let loX   = Math.max(0, (Math.min(points[0].x, Math.min(points[1].x, points[2].x)) - 1) / 16)
        let loY   = Math.max(0, (Math.min(points[0].y, Math.min(points[1].y, points[2].y)) - 1) / 16)
        let hiX   = Math.min(maxX, (Math.max(points[0].x, Math.max(points[1].x, points[2].x)) + 31) / 16)
        let hiY   = Math.min(maxY, (Math.max(points[0].y, Math.max(points[1].y, points[2].y)) + 31) / 16)
        let cells = cast(u64, Math.max(0, hiX - loX)) * cast(u64, Math.max(0, hiY - loY))
        if cells > deref budget
        {
            return -1
        }

        deref budget -= cells
        for y in loY until hiY
        {
            for x in loX until hiX
            {
                var inside = true
                for edge in edges
                {
                    inside = inside and edge.constant + PixelSubdivisions * (edge.dx * y - edge.dy * x) >= 0
                }

                if inside
                {
                    raster[cast(u64, y) * width + cast(u32, x)] = 1
                }
            }
        }
    }

    var cells = 0_s32
    for occupied in raster
    {
        cells += cast(s32, occupied)
    }

    return cells
}
