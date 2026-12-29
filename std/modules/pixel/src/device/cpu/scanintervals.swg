#global #[Swag.StrictSafety]

using Core, Core.Math

// A stroke sample usually resolves only a few intervals. The overflow keeps its allocation
// between bands, while the short rows operate in the same storage as their count.
internal struct StrokeIntervalRow
{
    const InlineCount = 4
    count:    u64
    local:    [InlineCount] ScanInterval
    overflow: Array!{ScanInterval}
}

private impl StrokeIntervalRow
{
    #[Swag.Inline, Swag.Trusted("'local' or 'overflow' holds 'count' intervals: 'add' and 'clear' are the only places that write them")]
    mtd storage()->[*] ScanInterval => .count > InlineCount ? .overflow.storage() : cast([*] ScanInterval, ref .local[0])

    #[Swag.Inline]
    mtd add(interval: ScanInterval)
    {
        if .count < InlineCount
        {
            .local[.count] = interval
        }
        else
        {
            if .count == InlineCount
            {
                .overflow.add(.local)
            }

            .overflow.add(interval)
        }

        .count += 1
    }

    mtd clear()
    {
        .overflow.clear()
        .count = 0
    }
}

#[Swag.Inline, Swag.Trusted("Each caller passes two indices below the count of the row, which its switch on that count shows")]
private func compareSwapIntervals(intervals: [*] ScanInterval, first, second: u64)
{
    if intervals[first].left > intervals[second].left
    {
        let value = intervals[first]
        intervals[first]  = intervals[second]
        intervals[second] = value
    }
}

internal impl ScanScratch
{
    mtd startIntervalRows(height: s32)->[..] StrokeIntervalRow
        where ends .intervalRows
    {
        let count = cast(u64, height) * VerticalSamples
        .intervalRows.growResize(count)
        let rows = .intervalRows.toSlice()[until count]
        for ref row in rows
        {
            row.clear()
        }

        return rows
    }

    mtd resolveIntervals(rows: [..] StrokeIntervalRow, row, width: s32)->struct {values: [*] f32, first, end: u64}
        where ends .coverage
    {
        .coverage.growResize(cast(u64, width))
        var coverage: [*] f32
        #[Swag.Trusted("'growResize' just gave 'coverage' at least the 'width' values that this address is used for")]
        {
            coverage = .coverage.storage()
        }

        let start    = cast(u64, row) * VerticalSamples
        let samples  = rows[start until start + VerticalSamples]
        var low      = cast(f32, width)
        var high: f32
        #[Swag.Trusted("'storage' gives the 'count' intervals of the row, and each index and slice here stays below this count")]
        {
            for ref sample in samples where sample.count
            {
                var ordered   = true
                let intervals = sample.storage()
                var previous: f32
                for index in sample.count
                {
                    let item = intervals[index]
                    ordered  = ordered and previous <= item.left
                    previous = item.left
                    high     = Math.max(high, item.right)
                }

                if not ordered
                {
                    switch sample.count
                    {
                    case 1:
                        break

                    case 2:
                        compareSwapIntervals(intervals, 0, 1)

                    case 3:
                        compareSwapIntervals(intervals, 0, 1)
                        compareSwapIntervals(intervals, 1, 2)
                        compareSwapIntervals(intervals, 0, 1)

                    case 4:
                        compareSwapIntervals(intervals, 0, 1)
                        compareSwapIntervals(intervals, 2, 3)
                        compareSwapIntervals(intervals, 0, 2)
                        compareSwapIntervals(intervals, 1, 3)
                        compareSwapIntervals(intervals, 1, 2)

                    default:
                        Slice.sort(Swag.makeSlice(intervals, sample.count), func||(lhs, rhs) => lhs.left <=> rhs.left)
                    }
                }

                low = Math.min(low, intervals[0].left)
            }
        }

        let first = cast(u64, Math.floor(low))
        let end   = cast(u64, Math.ceil(high))
        if first >= end
        {
            return {coverage, 0, 0}
        }

        #[Swag.Trusted("'coverage' has 'width' values, and 'addStrokeIntervals' clamps each interval between bounds that its caller keeps there")]
        {
            Memory.clear(coverage + first, (end - first) * #sizeof(f32))
            for ref sample in samples where sample.count
            {
                paintIntervals(coverage, Swag.makeSlice(sample.storage(), sample.count))
            }
        }

        return {coverage, first, end}
    }

    #[Swag.Inline]
    func paintIntervals(coverage: [*] f32, intervals: [..] const ScanInterval)
    {
        var covered = intervals[0]
        for interval in intervals[1 until intervals.count]
        {
            if interval.left > covered.right
            {
                addCoverageSpan(coverage, covered.left, covered.right)
                covered = interval
            }
            else
            {
                covered.right = Math.max(covered.right, interval.right)
            }
        }

        addCoverageSpan(coverage, covered.left, covered.right)
    }
}

private struct IntervalEdge
{
    point: u64
    end:   s32
    x, y, dx, dy, invDy: f64
}

// Projects a quad's four vertices onto the same sample grid as the scalar collector.
#[Swag.Inline, Swag.Trusted("The only caller passes a source of four points, and 'points' and 'samples' of at least four elements")]
private func projectStrokeQuad(source: [*] const Vector2, transform: *const Transform2, origin: Vector2, start, end: s32, points: [*] Vector2, samples: [*] s32)->struct {valid: bool, low, high: s32, top, bottom: u64}
{
    using Math.Simd
    #assert(#sizeof(Vector2) == 2 * #sizeof(f32))
    let input = cast([*] const u32, source)
    let p01   = load(input)
    let p23   = load(input + 4)
    let lo    = Swag.vecInterleaveLo(p01, p23)
    let hi    = Swag.vecInterleaveHi(p01, p23)
    let x     = cast #bit(F32x4, Swag.vecInterleaveLo(lo, hi))
    let y     = cast #bit(F32x4, Swag.vecInterleaveHi(lo, hi))
    let px    = x * transform.m11 + y * transform.m21 + transform.tx - origin.x
    let py    = x * transform.m12 + y * transform.m22 + transform.ty - origin.y
    if not allTrue((Math.abs(px) <= splat(Swag.F32.Max)) & (Math.abs(py) <= splat(Swag.F32.Max)))
    {
        return {false, 0, 0, 0, 0}
    }

    let abscissae = cast #bit(U32x4, px)
    let ordinates = cast #bit(U32x4, py)
    let output    = cast([*] u32, points)
    store(output, Swag.vecInterleaveLo(abscissae, ordinates))
    store(output + 4, Swag.vecInterleaveHi(abscissae, ordinates))

    let grid = Math.ceil(py * cast(f32, VerticalSamples) - 0.5)
    let rows = truncateToS32(Math.clamp(grid, splat(cast(f32, start)), splat(cast(f32, end))))
    store(samples, rows)
    let low    = minimum(rows)
    let high   = maximum(rows)
    let top    = cast(u64, Math.trailingZeros(bitmask(rows == splat(low))))
    let bottom = cast(u64, Math.trailingZeros(bitmask(rows == splat(high))))
    return {true, low, high, top, bottom}
}

// Both chains of a vertically monotone stroke fragment cover the same sample rows.
// Pair their crossings as they are generated, so the winding resolver sees only intervals.
internal func addStrokeIntervals(rows: [..] StrokeIntervalRow, source: [..] const Vector2, transform: *const Transform2, origin: Vector2, forwardRight: bool, firstRow: s32, minX, maxX: f32)->bool
    where ends rows
{
    const Capacity = 16
    if source.count < 3 or source.count > Capacity
    {
        return false
    }

    var points:      [Capacity] Vector2
    var samples:     [Capacity] s32
    let start = firstRow * VerticalSamples
    let end   = cast(s32, rows.count)
    var low   = end
    var high  = start
    var top, bottom: u64
    if source.count == 4
    {
        let quad = projectStrokeQuad(source.buffer, transform, origin, start, end, ref points[0], ref samples[0])
        if not quad.valid
        {
            return false
        }

        low    = quad.low
        high   = quad.high
        top    = quad.top
        bottom = quad.bottom
    }
    else
    {
        for p, index in source
        {
            let point = transform.transformPoint(p) - origin
            if not point.isFinite()
            {
                return false
            }

            let row = cast(s32, Math.clamp(Math.ceil(point.y * VerticalSamples - 0.5), cast(f32, start), cast(f32, end)))
            points[index]  = point
            samples[index] = row
            if row < low
            {
                low = row
                top = index
            }

            if row > high
            {
                high   = row
                bottom = index
            }
        }
    }

    if low >= high
    {
        return true
    }

    let count      = source.count
    var previous   = top
    var increasing = true
    for _ in count
    {
        let next = previous + 1 == count ? 0_u64 : previous + 1
        if previous == bottom
        {
            increasing = false
        }

        if increasing ? samples[next] < samples[previous] : samples[next] > samples[previous]
        {
            return false
        }

        previous = next
    }

    var cursor = low
    var edges  = [IntervalEdge{point: top, end: low}, IntervalEdge{point: top, end: low}]
    while cursor < high
    {
        for ref edge, side in edges
        {
            while edge.end <= cursor
            {
                let from = edge.point
                let next = side == 0 ? (from + 1 == count ? 0_u64 : from + 1) : (from == 0 ? count - 1 : from - 1)
                edge.point = next
                edge.end   = samples[next]
                if edge.end > cursor
                {
                    let a = points[from]
                    let b = points[next]
                    edge.x     = cast(f64, a.x)
                    edge.y     = cast(f64, a.y)
                    edge.dx    = cast(f64, b.x) - edge.x
                    edge.dy    = cast(f64, b.y) - edge.y
                    edge.invDy = 1.0 / edge.dy
                }
            }
        }

        let stop  = Math.min(edges[0].end, edges[1].end)
        let right = edges[forwardRight ? 0 : 1]
        let left  = edges[forwardRight ? 1 : 0]
        if stop - cursor < 4
        {
            for row in cursor until stop
            {
                let y = (cast(f64, row) + 0.5) / VerticalSamples
                let a = Math.clamp(cast(f32, left.x + left.dx * ((y - left.y) * left.invDy)), minX, maxX)
                let b = Math.clamp(cast(f32, right.x + right.dx * ((y - right.y) * right.invDy)), minX, maxX)
                if b < a
                {
                    return false
                }

                if a < b
                {
                    let list = ref rows[row]
                    if list.count
                    {
                        #[Swag.Trusted("A row with a count has that many intervals in 'storage'")]
                        {
                            let previous = list.storage() + list.count - 1
                            if a <= previous.right and b >= previous.left
                            {
                                previous.left  = Math.min(previous.left, a)
                                previous.right = Math.max(previous.right, b)
                                continue
                            }
                        }
                    }

                    list.add({a, b})
                }
            }
        }
        else
        {
            let y         = (cast(f64, cursor) + 0.5) / VerticalSamples
            var xLeft     = left.x + left.dx * ((y - left.y) * left.invDy)
            var xRight    = right.x + right.dx * ((y - right.y) * right.invDy)
            let leftStep  = left.dx * left.invDy / cast(f64, VerticalSamples)
            let rightStep = right.dx * right.invDy / cast(f64, VerticalSamples)
            for row in cursor until stop
            {
                let a = Math.clamp(cast(f32, xLeft), minX, maxX)
                let b = Math.clamp(cast(f32, xRight), minX, maxX)
                if b < a
                {
                    return false
                }

                if a < b
                {
                    let list = ref rows[row]
                    if list.count
                    {
                        #[Swag.Trusted("A row with a count has that many intervals in 'storage'")]
                        {
                            let previous = list.storage() + list.count - 1
                            if a <= previous.right and b >= previous.left
                            {
                                previous.left  = Math.min(previous.left, a)
                                previous.right = Math.max(previous.right, b)
                                xLeft          += leftStep
                                xRight         += rightStep
                                continue
                            }
                        }
                    }

                    list.add({a, b})
                }

                xLeft  += leftStep
                xRight += rightStep
            }
        }

        cursor = stop
    }

    return true
}
