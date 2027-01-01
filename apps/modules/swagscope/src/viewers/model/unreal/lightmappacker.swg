#global #[Swag.StrictSafety]
#global internal
#global #[Swag.StrictFloat]
#global namespace Viewers.Model.Unreal

using Core, Core.Math

private const FirstSupportedLayout = 3
private const ForcedPaddingLayout  = 7
private const TwoAxisLayout        = 8
private const ExtentScoreLayout    = 9
private const LastSupportedLayout  = 10
private const MaximumAtlasSide     = 2048
private const MaximumFitWork       = 64_000_000_u64
private const MaximumPackingPasses = 24

private struct IslandTransform
{
    u, v: Vector2
    bias: Vector2
}

private impl IslandTransform
{
    mtd const apply(uv: Vector2)->Vector2 => .u * uv.x + .v * uv.y + .bias
}

private struct AtlasPoint
{
    x, y: u32
}

private struct AtlasShape
{
    width, height: u32
}

private struct AtlasWord
{
    x, y: u32
    bits: u64
}

private struct IslandRaster
{
    shape: AtlasShape
    words: Array!{AtlasWord}
    key:   Guid128
    used:  u32
}

private struct IslandPlacement
{
    offset:    AtlasPoint
    transform: IslandTransform
    raster:    IslandRaster
}

private struct LightmapPacking
{
    images: Array!{IslandTransform}
    used:   u32
    valid:  bool
}

private struct AtlasSearch
{
    side:     u32
    stride:   u32
    version:  s32
    budget:   u64 = MaximumFitWork
    occupied: Array!{u64}
    pixels:   Array!{u8}
    foundAt:  HashTable!{Guid128, AtlasPoint}
}

func repackLightmapIslands(mesh: LightmapChartInput, normals: [..] const Vector3, settings: LightmapLayoutSettings)->Array!{Vector2}
{
    if settings.version < FirstSupportedLayout or
       settings.version > LastSupportedLayout or
       settings.resolution <= 2 or
       settings.resolution > MaximumAtlasSide
    {
        return {}
    }

    let charts = findLightmapIslands(mesh, normals, settings)
    if charts.islands.isEmpty()
    {
        return {}
    }

    let padding    = settings.version >= ForcedPaddingLayout ? 2_u32 : 0_u32
    let resolution = settings.resolution - padding
    let packed     = packLightmapAtlas(ref charts, resolution, settings.version)
    if not packed.valid
    {
        return {}
    }

    var result:  Array!{Vector2}
    var written: Array!{bool}
    result.resize(mesh.coordinates.count)
    written.resize(mesh.coordinates.count)
    let inverseSide = 1 / cast(f32, resolution)
    for chart, i in charts.islands
    {
        var transform = packed.images[i]
        transform.u    *= inverseSide
        transform.v    *= inverseSide
        transform.bias *= inverseSide
        for t in charts.triangles.toSlice()[chart.first until chart.first + chart.count]
        {
            for k in 3
            {
                let wedge = t * 3 + k
                let index = mesh.triangles[wedge]
                let value = transform.apply(charts.coordinates[wedge])
                if not value.isFinite() or
                   value.x < 0 or
                   value.y < 0 or
                   value.x > 1 or
                   value.y > 1 or
                   (written[index] and result[index] != value)
                {
                    return {}
                }

                result[index]  = value
                written[index] = true
            }
        }
    }

    return #move result
}

private func packLightmapAtlas(charts: *const LightmapIslands, side: u32, version: s32)->LightmapPacking
{
    var area = 0_f32
    for chart in charts.islands
    {
        area += chart.area * chart.density.x * chart.density.y
    }

    if not Math.isFinite(area) or area <= 0
    {
        return {}
    }

    var search = AtlasSearch{side: side, stride: (side + 63) / 64, version: version}
    search.occupied.resize(cast(u64, search.stride) * side)
    search.pixels.resize(cast(u64, side) * side)
    let pixels = cast(f32, side)
    let total  = pixels * pixels
    var upper  = pixels * Math.sqrt(1 / area)
    var lower  = pixels * Math.sqrt(0.5 / area)
    var best: LightmapPacking
    for _ in MaximumPackingPasses
    {
        best = search.pack(charts, area, lower)
        if best.valid or not search.budget
        {
            break
        }

        upper = lower
        lower *= 0.5
    }

    if not best.valid
    {
        return {}
    }

    for _ in 6
    {
        let middle  = (upper + lower) * 0.5
        var attempt = search.pack(charts, area, middle)
        if not search.budget
        {
            return {}
        }

        if attempt.valid
        {
            let stable = 100 * Math.abs(cast(f32, attempt.used) / total - cast(f32, best.used) / total) <= 1
            best = #move attempt
            if version >= TwoAxisLayout and stable
            {
                break
            }

            lower = middle
        }
        else
        {
            upper = middle
        }
    }

    return #move best
}

private impl AtlasSearch
{
    mtd pack(charts: *const LightmapIslands, area, size: f32)->LightmapPacking
    {
        Slice.fill(.occupied.toSlice(), 0_u64)
        .foundAt.clear()
        let scales = chartAtlasScales(charts.islands.toSlice(), cast(f32, .side - 1), area, size)
        var keys:   Array!{u64}
        var result: LightmapPacking
        result.images.resize(charts.islands.count)
        keys.reserve(charts.islands.count)
        for chart, i in charts.islands
        {
            let extent   = (chart.max - chart.min) * scales[i]
            let occupied = extent.x * extent.y
            if not Math.isFinite(occupied) or occupied < 0
            {
                return {}
            }

            // Use the chart ID order before the editor's descending area sort.
            keys.add((cast(u64, chart.id) << 32) | i)
        }

        keys.sort()
        for ref key in keys
        {
            let index   = deref key & 0xFFFF_FFFF
            let chart   = ref charts.islands[index]
            let extent  = (chart.max - chart.min) * scales[index]
            let areaKey = Swag.U32.Max - cast #bit(u32, extent.x * extent.y)
            deref key = (cast(u64, areaKey) << 32) | index
        }

        orderLightmapKeys(keys.toSlice())
        for key in keys
        {
            let index = key & 0xFFFF_FFFF
            var chosen: IslandPlacement
            if not .place(charts, ref charts.islands[index], scales[index], ref chosen)
            {
                return {}
            }

            .insert(chosen.raster.words.toSlice(), chosen.offset)
            result.images[index] = chosen.transform
            result.used += chosen.raster.used
        }

        result.valid = true
        return #move result
    }

    mtd place(charts: *const LightmapIslands, chart: *const LightmapIsland, scale: Vector2, chosen: *IslandPlacement)->bool
    {
        var best = Swag.U32.Max
        var raster:        IslandRaster
        var previousShape: AtlasShape
        for direction in 8
        {
            let orientation = cast(u32, direction)
            let transform   = orientIsland(chart, scale, orientation)
            let extent      = chart.max - chart.min
            let turned      = transform.u * extent.x + transform.v * extent.y
            let pixels      = cast(f32, .side)
            let shape       = AtlasShape{cast(u32, Math.min(pixels, Math.ceil(Math.abs(turned.x) + 1))),
                                         cast(u32, Math.min(pixels, Math.ceil(Math.abs(turned.y) + 1)))}
            var retained: AtlasShape
            switch orientation % 4
            {
            case 1:
                let width = .version >= 5 ? raster.shape.width : previousShape.width
                retained = raster.shape
                .flipRaster(width, raster.shape.height, true)

            case 3:
                retained = raster.shape
                .flipRaster(raster.shape.width, raster.shape.height, false)

            default:
                Slice.fill(.pixels.toSlice(), 0_u8)
                if not .drawIsland(charts, chart, transform, shape)
                {
                    return false
                }
            }

            previousShape = shape
            let rasterCells = cast(u64, shape.width) * shape.height
            if rasterCells >= .budget
            {
                .budget = 0
                return false
            }

            .budget -= rasterCells
            raster  = .readRaster(shape, retained)
            var offset: AtlasPoint
            if raster.used
            {
                if let previous = .foundAt.tryFind(raster.key)
                {
                    offset = previous.value
                }

                let start = offset
                if not .find(raster.words.toSlice(), raster.shape, best, ref offset)
                {
                    continue
                }

                .foundAt[raster.key] = offset

                // Older layouts also test the geometric rectangle after finding a new offset.
                if .version < TwoAxisLayout and
                   (offset.x != start.x or offset.y != start.y) and
                   not .find(raster.words.toSlice(), shape, best, ref offset)
                {
                    continue
                }
            }

            let score = .score(offset, shape)
            if score < best
            {
                best = score
                chosen.offset         = offset
                chosen.transform      = transform
                chosen.transform.bias += {cast(f32, offset.x), cast(f32, offset.y)}
                chosen.raster         = raster
                if not offset.x and not offset.y
                {
                    break
                }
            }
        }

        return .budget != 0 and best != Swag.U32.Max
    }

    mtd drawIsland(charts: *const LightmapIslands, chart: *const LightmapIsland, transform: IslandTransform, shape: AtlasShape)->bool
    {
        let limit = cast(f32, .side) + 0.5
        for t in charts.triangles.toSlice()[chart.first until chart.first + chart.count]
        {
            var points: [3] Vector2
            for k in 3
            {
                let uv = transform.apply(charts.coordinates[t * 3 + k]) - Vector2{0.5, 0.5}
                if not uv.isFinite() or uv.x < -0.5 or uv.y < -0.5 or uv.x > limit or uv.y > limit
                {
                    .budget = 0
                    return false
                }

                points[k] = uv
            }

            if not rasterizeLightmapTriangle(points, cast(s32, shape.width), cast(s32, shape.height), .side, .pixels.toSlice(), ref .budget)
            {
                .budget = 0
                return false
            }
        }

        return true
    }

    mtd flipRaster(width, height: u32, horizontal: bool)
    {
        if horizontal
        {
            for y in height
            {
                for x in width / 2
                {
                    let row = cast(u64, y) * .side
                    swap(ref .pixels[row + x], ref .pixels[row + width - 1 - x])
                }
            }
        }
        else
        {
            for y in height / 2
            {
                for x in width
                {
                    swap(ref .pixels[cast(u64, y) * .side + x], ref .pixels[cast(u64, height - 1 - y) * .side + x])
                }
            }
        }
    }

    mtd const readRaster(shape, retained: AtlasShape)->IslandRaster
    {
        var result: IslandRaster
        var digest: Hash.Md5

        // The key describes the occupied mask. Empty pixels outside the rectangle are zero.
        for y in shape.height
        {
            var word = 0_u64
            let row  = cast(u64, y) * .side
            for x in shape.width
            {
                if .pixels[row + x]
                {
                    word                |= 1_u64 << (x % 64)
                    result.used         += 1
                    result.shape.width  = Math.max(result.shape.width, cast(u32, x + 1))
                    result.shape.height = cast(u32, y + 1)
                }

                if (x + 1) % 64 == 0 or x + 1 == shape.width
                {
                    if word
                    {
                        result.words.add({cast(u32, x / 64), cast(u32, y), word})
                    }

                    word = 0
                }
            }
        }

        // Flipping may leave empty trailing rows inside the editor's recorded extent.
        result.shape.width  = Math.max(result.shape.width, retained.width)
        result.shape.height = Math.max(result.shape.height, retained.height)
        var heightBytes: [4] u8
        Math.writeLittleEndian!{u32}(heightBytes, 0, result.shape.height)
        digest.update(heightBytes)

        // Hash coordinates and bits so masks with identical used runs share a key.
        for word in result.words
        {
            var bytes: [16] u8
            Math.writeLittleEndian!{u32}(bytes, 0, word.x)
            Math.writeLittleEndian!{u32}(bytes, 4, word.y)
            Math.writeLittleEndian!{u64}(bytes, 8, word.bits)
            digest.update(bytes)
        }

        let key = digest.finalize()
        result.key = Guid128.fromBytes(key)
        return #move result
    }

    mtd const score(point: AtlasPoint, shape: AtlasShape)->u32
    {
        if .version >= ExtentScoreLayout
        {
            return point.x + shape.width + point.y + shape.height
        }

        return point.x + point.y * .side
    }

    mtd find(words: [..] const AtlasWord, shape: AtlasShape, best: u32, offset: *AtlasPoint)->bool
    {
        if shape.width > .side or shape.height > .side or .score(deref offset, shape) >= best
        {
            return false
        }

        let vertical = .version >= TwoAxisLayout and shape.height > shape.width
        let width    = .side - shape.width
        let height   = .side - shape.height
        let from     = vertical ? offset.x : offset.y
        let end      = vertical ? width : height
        let cross    = vertical ? height : width
        if from > end
        {
            return false
        }

        for i in from until end + 1
        {
            for j in cross + 1
            {
                if words.count >= .budget
                {
                    .budget = 0
                    return false
                }

                let point = vertical ? AtlasPoint{cast(u32, i), cast(u32, j)} : AtlasPoint{cast(u32, j), cast(u32, i)}
                .budget -= words.count
                if .fits(words, point)
                {
                    deref offset = point
                    return true
                }
            }
        }

        return false
    }

    mtd const fits(words: [..] const AtlasWord, offset: AtlasPoint)->bool
    {
        let shift = offset.x % 64
        let base  = offset.x / 64
        for word in words
        {
            let at    = cast(u64, word.y + offset.y) * .stride + base + word.x
            let upper = shift ? word.bits >> (64 - shift) : 0_u64
            if (.occupied[at] & (word.bits << shift)) or (upper and (.occupied[at + 1] & upper))
            {
                return false
            }
        }

        return true
    }

    mtd insert(words: [..] const AtlasWord, offset: AtlasPoint)
    {
        let shift = offset.x % 64
        let base  = offset.x / 64
        for word in words
        {
            let at = cast(u64, word.y + offset.y) * .stride + base + word.x
            .occupied[at] |= word.bits << shift
            let upper = shift ? word.bits >> (64 - shift) : 0_u64
            if upper
            {
                .occupied[at + 1] |= upper
            }
        }
    }
}

private func orientIsland(chart: *const LightmapIsland, scale: Vector2, turn: u32)->IslandTransform
{
    var result: IslandTransform
    switch turn
    {
    case 0: result.u = {scale.x, 0}
        result.v = {0, scale.y}

    case 1: result.u = {-scale.x, 0}
        result.v = {0, scale.y}

    case 2: result.u = {0, -scale.x}
        result.v = {scale.y, 0}

    case 3: result.u = {0, scale.x}
        result.v = {scale.y, 0}

    case 4: result.u = {-scale.x, 0}
        result.v = {0, -scale.y}

    case 5: result.u = {scale.x, 0}
        result.v = {0, -scale.y}

    case 6: result.u = {0, scale.x}
        result.v = {-scale.y, 0}

    case 7: result.u = {0, -scale.x}
        result.v = {-scale.y, 0}
    }

    let edgeU = result.u.x < 0 or result.u.y < 0 ? chart.max.x : chart.min.x
    let edgeV = result.v.x < 0 or result.v.y < 0 ? chart.max.y : chart.min.y
    result.bias = result.u * -edgeU - result.v * edgeV + Vector2{0.5, 0.5}
    return result
}

private func chartAtlasScales(charts: [..] const LightmapIsland, limit, area, size: f32)->Array!{Vector2}
{
    var order:  Array!{u64}
    var scales: Array!{Vector2}
    scales.reserve(charts.count)
    for chart, i in charts
    {
        scales.add(chart.density * size)
        order.add((cast(u64, chart.id) << 32) | i)
    }

    order.sort()
    var ratio = 1_f32
    for _ in 1000
    {
        var saturated = 0_u64
        var covered   = 0_f32
        for key in order
        {
            let i      = key & 0xFFFF_FFFF
            let extent = charts[i].max - charts[i].min
            let scaled = (extent * scales[i]) * ratio
            if Math.max(scaled.x, scaled.y) + 0.01 > limit
            {
                let uniform = limit / Math.max(extent.x, extent.y)
                scales[i] = {uniform, uniform}
                saturated += 1
            }
            else
            {
                scales[i] *= ratio
            }

            covered += charts[i].area * scales[i].x * scales[i].y
        }

        if not saturated or saturated == charts.count
        {
            break
        }

        ratio = size * Math.sqrt(area / covered)
        if ratio < 1.01
        {
            break
        }
    }

    ratio = 1
    for _ in 1000
    {
        var saturated = 0_u64
        var covered   = 0_f32
        for key in order
        {
            let i      = key & 0xFFFF_FFFF
            let extent = charts[i].max - charts[i].min
            let scaled = (extent * scales[i]) * ratio
            let maxX   = scaled.x + 0.01 > limit
            let maxY   = scaled.y + 0.01 > limit
            scales[i] = {maxX ? limit / extent.x : scales[i].x * ratio, maxY ? limit / extent.y : scales[i].y * ratio}
            saturated += cast(u32, maxX) + cast(u32, maxY)
            covered   += charts[i].area * scales[i].x * scales[i].y
        }

        if not saturated or saturated == charts.count * 2
        {
            break
        }

        ratio = size * Math.sqrt(area / covered)
        if ratio < 1.01
        {
            break
        }
    }

    return #move scales
}
