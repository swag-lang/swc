#global #[Swag.StrictSafety]

using Core, Core.Math

internal const VerticalSamples = 4

// A crossing of a horizontal sample line and one directed contour edge.
internal struct Crossing
{
    x:       f32
    winding: s32
}

internal struct ScanSample
{
    y:         f64
    crossings: Array!{Crossing}
}

internal struct ScanInterval
{
    left, right: f32
}

internal struct ScanScratch
{
    rows:         Array!{ScanSample}
    intervals:    [VerticalSamples] Array!{ScanInterval}
    coverage:     Array!{f32}
    order:        Array!{u32}
    reordered:    Array!{Crossing}
    keys, sorted: Array!{u64}
    intervalRows: Array!{StrokeIntervalRow}
}

internal impl ScanScratch
{
    // Reuses the crossing buffers of the preceding shape or tile.
    mtd startRows(height: s32)->[..] ScanSample
        where ends .order
        where ends .rows
    {
        .order.clear()
        let count = cast(u64, height) * VerticalSamples
        if .rows.count < count
        {
            let first = .rows.count
            .rows.resize(count)

            // The sample grid is local to the tile, so its ordinates survive clearing the rows.
            for row in first until count
            {
                .rows[row].y = cast(f64, (cast(f32, row) + 0.5) / VerticalSamples)
            }
        }

        let crossings = .rows.toSlice()[0 until count]
        for ref line in crossings
        {
            line.crossings.clear()
        }

        return crossings
    }

    // The same set of edges usually crosses multiple nearby samples. Reusing the
    // previous permutation often leaves only local exchanges. The repair has a
    // fixed budget, so a different set of edges falls back to a full sort.
    #[Swag.Trusted("Each of the two scratch blocks has the count of the line, and 'order' only holds indices below the count that it has")]
    mtd reorderLine(line: *Array!{Crossing})->bool
        where ends .reordered
    {
        let count = line.count
        if .order.count != count
        {
            return false
        }

        .reordered.growResize(count)
        let old       = line.storage()
        let target    = .reordered.storage()
        let order     = .order.storage()
        var exchanges = 16 + count / 8
        for index in count
        {
            let original = order[index]
            let crossing = old[original]
            var slot     = index
            while slot and target[slot - 1].x > crossing.x
            {
                if not exchanges
                {
                    return false
                }

                exchanges    -= 1
                target[slot] = target[slot - 1]
                order[slot]  = order[slot - 1]
                slot         -= 1
            }

            target[slot] = crossing
            order[slot]  = original
        }

        Memory.copy(old, target, count * #sizeof(Crossing))
        return true
    }

    #[Swag.Trusted("Each block has at least the count of the line, and each index comes from a loop below it, from the counts of the keys, or from a key that holds it")]
    mtd sortLine(line: *Array!{Crossing})
        where ends .keys
        where ends .order
        where ends .reordered
        where ends .sorted
    {
        #[Swag.Inline, Swag.Trusted("The only caller passes the block of a line with its count, and each index stays below it")]
        func insertWithGap(points: [*] Crossing, count, gap: u64)
        {
            for index in gap until count
            {
                let crossing = points[index]
                var target   = index
                while target >= gap and points[target - gap].x > crossing.x
                {
                    points[target] = points[target - gap]
                    target         -= gap
                }

                points[target] = crossing
            }
        }

        if line.count < 128
        {
            let points = line.storage()

            // A few coarse passes move out-of-order crossings before the final insertion pass.
            if line.count > 8
            {
                var index = 1_u64
                while index < line.count and points[index - 1].x <= points[index].x
                {
                    index += 1
                }

                if index == line.count
                {
                    return
                }

                for gap in [23_u64, 10, 4]
                {
                    insertWithGap(points, line.count, gap)
                }
            }

            insertWithGap(points, line.count, 1)
            return
        }

        if .reorderLine(line)
        {
            return
        }

        // Sort the original indices by the nonnegative float's unsigned bits.
        // The indices themselves are payload and do not take part in the sort.
        .keys.growResize(line.count)
        .sorted.growResize(line.count)
        .order.resize(line.count)
        .reordered.growResize(line.count)
        var source    = .keys.storage()
        var target    = .sorted.storage()
        let crossings = line.storage()
        for index in line.count
        {
            let key = cast #bit(u32, crossings[index].x) & 0x7FFF_FFFF
            source[index] = (cast(u64, key) << 32) | index
        }

        for digit in 4
        {
            let shift = 32 + digit * 8
            var offsets: [256] u64
            for index in line.count
            {
                offsets[(source[index] >> shift) & 0xFF] += 1
            }

            var total = 0_u64
            for ref offset in offsets
            {
                let count = deref offset
                deref offset = total
                total        += count
            }

            for index in line.count
            {
                let key    = source[index]
                let bucket = (key >> shift) & 0xFF
                target[offsets[bucket]] = key
                offsets[bucket]         += 1
            }

            swap(ref source, ref target)
        }

        let ordered = .reordered.storage()
        for index in line.count
        {
            let original = cast(u32, source[index] & Swag.U32.Max)
            .order[index]  = original
            ordered[index] = crossings[original]
        }

        Memory.copy(crossings, ordered, line.count * #sizeof(Crossing))
    }

    // Opposite crossings make one interval. When all pairs have the same
    // winding inside, the nonzero rule is the union of those intervals.
    #[Swag.Trusted("Both indices of a pair are below the count of the line")]
    func prepareIntervals(line: *const Array!{Crossing}, intervals: *[VerticalSamples] Array!{ScanInterval}, row: u64)->struct {valid: bool, left, right: f32}
        where ends intervals
        where intervals apart from line
    {
        let target = ref (deref intervals)[row]
        target.clear()
        let points   = line.storage()
        var direction: s32
        var low      = Swag.F32.Max
        var high     = 0.0_f32
        var previous = 0.0_f32
        var ordered  = true
        for index in line.count / 2
        {
            let a = points[index * 2]
            let b = points[index * 2 + 1]
            if a.winding != -b.winding
            {
                return {false, 0, 0}
            }

            if a.x == b.x
            {
                continue
            }

            let ascending = a.x < b.x
            let winding   = ascending ? a.winding : b.winding
            if not winding or (direction and winding != direction)
            {
                return {false, 0, 0}
            }

            direction = winding
            let left  = ascending ? a.x : b.x
            let right = ascending ? b.x : a.x
            target.add({left, right})
            ordered  = ordered and left >= previous
            previous = left
            low      = Math.min(low, left)
            high     = Math.max(high, right)
        }

        if not target.count
        {
            return {false, 0, 0}
        }

        if not ordered
        {
            target.sort(func||(lhs, rhs) => lhs.left <=> rhs.left)
        }

        return {true, low, high}
    }

    #[Swag.Inline, Swag.Trusted("The callers give a row with a value for each column up to 'right', which is above 'left', which is not negative")]
    func addCoverageSpan(coverage: [*] f32, left, right: f32)
    {
        let start = cast(u64, Math.floor(left))
        let last  = cast(u64, Math.ceil(right)) - 1
        if start == last
        {
            coverage[start] += right - left
            return
        }

        coverage[start] += cast(f32, start + 1) - left
        var column = start + 1
        let one    = Math.Simd.splat(1.0_f32)
        while last - column >= 4
        {
            let pixels = coverage + column
            Math.Simd.store(pixels, Math.Simd.load(pixels) + one)
            column += 4
        }

        for tail in column until last
        {
            coverage[tail] += 1
        }

        coverage[last] += right - cast(f32, last)
    }

    // Integrates horizontal coverage at four vertical sample positions per device row.
    #[Swag.Trusted("'coverage' has 'width' values, and the crossings are clamped between bounds that the callers keep within this width")]
    mtd resolveRow(crossings: [..] ScanSample, row, width: s32, evenOdd, fullRow: bool, sortedRows = false)->struct {values: [*] f32, first, end: u64}
        where ends .coverage
        where ends .intervals
        where ends .keys
        where ends .order
        where ends .reordered
        where ends .sorted
        where .intervals apart from crossings
    {
        if .coverage.count < cast(u64, width)
        {
            .coverage.resize(cast(u64, width))
        }

        let rowStart = cast(u64, row) * VerticalSamples
        let samples  = crossings[rowStart until rowStart + VerticalSamples]

        var low  = cast(f32, width)
        var high = 0.0_f32
        var unionRows: [VerticalSamples] bool
        for ref sample, index in samples where sample.crossings.count > 1
        {
            let line = ref sample.crossings
            if not sortedRows
            {
                if line.count >= 16 and not (line.count & 1) and not evenOdd and not fullRow
                {
                    let {valid, left, right} = prepareIntervals(line, ref .intervals, index)
                    if valid
                    {
                        unionRows[index] = true
                        low  = Math.min(low, left)
                        high = Math.max(high, right)
                        continue
                    }
                }

                .sortLine(line)
            }

            low  = Math.min(low, line[0].x)
            high = Math.max(high, line[line.count - 1].x)
        }

        // For a sloped edge most of the bounding-box row has no crossings.
        // A texture mask still needs initialized zeros outside the covered interval.
        let first = fullRow ? 0_u64 : cast(u64, Math.floor(low))
        let end   = fullRow ? cast(u64, width) : cast(u64, Math.ceil(high))
        let coverage = .coverage.storage()
        if first >= end
        {
            return {coverage, 0, 0}
        }

        Memory.clear(coverage + first, (end - first) * #sizeof(f32))
        if evenOdd
        {
            // Every crossing is one directed edge, so either direction flips parity.
            for ref line in samples
            {
                let count = line.crossings.count
                var edges = line.crossings.storage()
                if count == 2
                {
                    let left  = edges[0].x
                    let right = edges[1].x
                    if right > left
                    {
                        addCoverageSpan(coverage, left, right)
                    }

                    continue
                }

                for _ in count / 2
                {
                    let left  = edges[0].x
                    let right = edges[1].x
                    if right > left
                    {
                        addCoverageSpan(coverage, left, right)
                    }

                    edges += 2
                }
            }

            return {coverage, first, end}
        }

        for ref line, index in samples
        {
            if unionRows[index]
            {
                paintIntervals(coverage, .intervals[index].toSlice())
                continue
            }

            var winding:  s32
            var previous: f32
            for crossing in line.crossings
            {
                let x = crossing.x
                if x > previous and winding != 0
                {
                    addCoverageSpan(coverage, previous, x)
                }

                winding  += crossing.winding
                previous = x
            }
        }

        return {coverage, first, end}
    }
}

// Quantizes four nonnegative coverage values with the scalar half-up rule.
#[Swag.Inline]
internal func roundScanAlpha4(scaled: Math.Simd.F32x4)->Math.Simd.U32x4
{
    let whole = Math.floor(scaled)

    // Keep the scalar rounding at values just below a half-integer.
    let roundUp = (scaled - whole >= Math.Simd.splat(0.5_f32)) & 1_u32

    // Integers this small map directly to the low mantissa bits at 2^23.
    let biased = cast #bit(Math.Simd.U32x4, whole + Math.Simd.splat(8_388_608.0_f32))
    return biased - 0x4B00_0000_u32 + roundUp
}

// Whole-pixel translations preserve this subpixel grid, including at a half step.
#[Swag.Inline]
internal func snapScanCoordinate(value: f64)->f32
{
    const Subdivisions = 256
    return cast(f32, Math.floor(value * Subdivisions + 0.5) / Subdivisions)
}

#[Swag.Inline]
internal func snapScanPoint(point: Vector2, transform: *const Transform2, density = 1.0_f32)->Vector2
{
    let x = cast(f64, point.x) * transform.m11 + cast(f64, point.y) * transform.m21 + transform.tx
    let y = cast(f64, point.x) * transform.m12 + cast(f64, point.y) * transform.m22 + transform.ty
    return {snapScanCoordinate(x * density), snapScanCoordinate(y * density)}
}

internal func addScanContour(crossings: [..] ScanSample, points: [..] const Vector2, transform: *const Transform2, density: f32, origin: Vector2, uniform: bool, width: f32, minimumX = 0.0_f32, firstRow = 0_s32, snapToGrid = false)
    where ends crossings
{
    #[Swag.Inline]
    func project(point: Vector2, transform: *const Transform2, density: f32, origin: Vector2, uniform, snapToGrid: bool)->Vector2
    {
        if uniform
        {
            return point * transform.m11 - origin
        }

        if snapToGrid
        {
            return snapScanPoint(point, transform, density) - origin
        }

        return transform.transformPoint(point) * density - origin
    }

    #[Swag.Inline]
    func rowIndex(y, first, limit: f32)->s64
    {
        return cast(s64, Math.clamp(Math.ceil(y * VerticalSamples - 0.5), first, limit))
    }

    #[Swag.Inline]
    func sampleRow(point: Vector2, first, limit: f32)->s64
    {
        if not point.isFinite()
        {
            return -1
        }

        return rowIndex(point.y, first, limit)
    }

    func addEdge(rows: [..] ScanSample, a, b: Vector2, aRow, bRow: s64, minimumX, width: f32, snapToGrid: bool)
    {
        let forward   = aRow < bRow
        let top       = forward ? a : b
        let bottom    = forward ? b : a
        let start     = cast(u64, forward ? aRow : bRow)
        let end       = cast(u64, forward ? bRow : aRow)
        let winding   = forward ? 1 : -1
        var constantX = top.x
        var constant  = top.x == bottom.x
        if not constant and minimumX > 0 and width <= 1_048_576
        {
            let low  = Math.min(top.x, bottom.x)
            let high = Math.max(top.x, bottom.x)

            // The margin leaves every interpolated crossing on the same clip boundary.
            if (high < minimumX - 1 or low > width + 1) and low >= -1_048_576 and high <= 1_048_576
            {
                constant  = true
                constantX = low
            }
        }

        if constant
        {
            let crossing = Crossing{Math.clamp(constantX, minimumX, width), winding}
            for row in start until end
            {
                rows[row].crossings.add(crossing)
            }

            return
        }

        let topX = cast(f64, top.x)
        let topY = cast(f64, top.y)
        let dx   = cast(f64, bottom.x) - topX
        let dy   = cast(f64, bottom.y) - topY
        for row in start until end
        {
            let sample  = ref rows[row]
            let portion = (sample.y - topY) / dy
            let cross   = topX + dx * portion
            let x       = snapToGrid ? snapScanCoordinate(cross) : cast(f32, cross)

            // Crossings outside the tile can share its boundary: between them
            // there is no span of visible pixels, only a change of winding.
            sample.crossings.add(Crossing{Math.clamp(x, minimumX, width), winding})
        }
    }

    let first = cast(f32, firstRow * VerticalSamples)
    let limit = cast(f32, crossings.count)
    if points.count < 2
    {
        return
    }

    if not uniform and not snapToGrid and transform.m12 == 0 and transform.m21 == 0
    {
        let scaleX       = transform.m11
        let scaleY       = transform.m22
        let translationX = transform.tx
        let translationY = transform.ty
        let last         = points[points.count - 1]
        var previousX    = last.x

        // Keep the product rounding used by full point projection before adding the translation.
        var previousY     = Math.mulAdd(last.y, scaleY, translationY) * density - origin.y
        var previousRow   = Math.isFinite(previousY) ? rowIndex(previousY, first, limit) : -1_s64
        var hasProjectedX = false
        for point in points
        {
            var x       = point.x
            let y       = Math.mulAdd(point.y, scaleY, translationY) * density - origin.y
            let row     = Math.isFinite(y) ? rowIndex(y, first, limit) : -1_s64
            let crosses = previousRow >= 0 and row >= 0 and previousRow != row
            if crosses
            {
                // The horizontal coordinate only matters when this edge crosses a sample row.
                if not hasProjectedX
                {
                    previousX = Math.mulAdd(previousX, scaleX, translationX) * density - origin.x
                }

                x = Math.mulAdd(x, scaleX, translationX) * density - origin.x
                if Math.isFinite(previousX) and Math.isFinite(x)
                {
                    addEdge(crossings, {previousX, previousY}, {x, y}, previousRow, row, minimumX, width, false)
                }
            }

            previousX     = x
            previousY     = y
            previousRow   = row
            hasProjectedX = crosses
        }

        return
    }

    // Adjacent edges share the projected vertex and its sample row.
    var previous    = project(points[points.count - 1], transform, density, origin, uniform, snapToGrid)
    var previousRow = sampleRow(previous, first, limit)
    for point in points
    {
        let next = project(point, transform, density, origin, uniform, snapToGrid)
        let row  = sampleRow(next, first, limit)
        if previousRow >= 0 and row >= 0 and previousRow != row
        {
            addEdge(crossings, previous, next, previousRow, row, minimumX, width, snapToGrid)
        }

        previous    = next
        previousRow = row
    }
}
