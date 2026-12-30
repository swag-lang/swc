//! Format: JPEG XL splines.
//! Role: Reads the curves of a frame and draws their Gaussian strokes over its color planes.

#global #[Swag.StrictSafety]
#global namespace Jxl
#global private
#global #[Swag.Safety(.NaN, false)]

using Swag, Core, Core.Errors

struct SplinePoint
{
    x, y: f32
}

struct Spline
{
    points: Array!{SplinePoint}
    colors: [3][32] f32     // Frequencies of the color along the curve.
    widths: [32] f32
}

internal struct SplineSet
{
    curves: Array!{Spline}
}

enum SplineContext: u32
{
    Precision
    Start
    CurveCount
    PointCount
    Point
    Frequency
}

const SplineLimit = 1_s64 << 23

func isSplinePosition(x, y: s64)->bool => x > -SplineLimit and x < SplineLimit and y > -SplineLimit and y < SplineLimit

func evaluateFrequencies(values: *const ([32] f32), position: f32)->f32
{
    var result = (deref values)[0]
    for i in 1_u32 until 32
    {
        result += (deref values)[i] * Math.cos(Math.ConstF32.Pi / 32 * cast(f32, i) * (position + 0.5))
    }

    return result * Math.ConstF32.Sqrt2
}

// Approximates the Gauss error function to four digits.
func errorFunction(value: f32)->f32
{
    let x      = Math.abs(value)
    var result = (((x * 7.77394369e-02 + 2.05260015e-04) * x + 2.32120216e-01) * x + 2.77820801e-01) * x + 1
    result *= result
    result = 1 - 1 / (result * result)
    return value < 0 ? -result : result
}

// Subdivides a centripetal Catmull-Rom curve into short lines.
func subdivide(points: [..] const SplinePoint)->Array!{SplinePoint}
{
    func along(a, b: SplinePoint, share: f32)->SplinePoint => {a.x + (b.x - a.x) * share, a.y + (b.y - a.y) * share}

    const Steps = 16_u32
    var result: Array!{SplinePoint}
    if points.count == 1
    {
        result.add(points[0])
        return #move result
    }

    let last  = points.count - 1
    let start = along(points[1], points[0], 2)
    let end   = along(points[last - 1], points[last], 2)
    result.reserve(last * Steps + 1)
    for index in last
    {
        let p:     [4] SplinePoint = [index ? points[index - 1] : start, points[index], points[index + 1], index + 2 <= last ? points[index + 2] : end]
        var spans: [3] f32
        var times: [4] f32
        for k in 3
        {
            let dx = p[k + 1].x - p[k].x
            let dy = p[k + 1].y - p[k].y
            spans[k]     = Math.sqrt(Math.sqrt(dx * dx + dy * dy))
            times[k + 1] = times[k] + spans[k]
        }

        result.add(p[1])
        for step in 1_u32 until Steps
        {
            let time = spans[0] + cast(f32, step) / Steps * spans[1]
            var a: [3] SplinePoint
            for k in 3
            {
                a[k] = along(p[k], p[k + 1], (time - times[k]) / spans[k])
            }

            let first  = along(a[0], a[1], (time - times[0]) / (spans[0] + spans[1]))
            let second = along(a[1], a[2], (time - times[1]) / (spans[1] + spans[2]))
            result.add(along(first, second, (time - times[1]) / spans[1]))
        }
    }

    result.add(points[last])
    return #move result
}

struct SplineDot
{
    center: SplinePoint
    weight: f32     // Length of curve the dot stands for.
}

// Places dots one pixel apart along the subdivided curve.
func placeDots(points: [..] const SplinePoint, limit: u64)->Array!{SplineDot} fail
{
    var result: Array!{SplineDot}
    result.add({points[0], 1})
    var previous = points[0]
    var traveled: f32
    var next:     u64
    while next < points.count
    {
        let dx     = points[next].x - previous.x
        let dy     = points[next].y - previous.y
        let length = Math.sqrt(dx * dx + dy * dy)
        if traveled + length >= 1
        {
            let share = (1 - traveled) / length
            previous = {previous.x + dx * share, previous.y + dy * share}
            traveled = 0
            result.add({previous, 1})
            if result.count > limit
            {
                fail InvalidFormatError{"JPEG XL splines cover too many pixels"}
            }

            continue
        }

        traveled += length
        previous = points[next]
        next     += 1
    }

    result.add({previous, traveled})
    return #move result
}

struct SplineReader
{
    #[Swag.View]
    input: *BitInput

    coding: EntropyCode
    run:    ResidualRun
}

impl SplineReader
{
    mtd number(context: SplineContext)->u32 fail
    {
        return try .run.readUnsigned(.input, ref .coding, cast(u32, context), Swag.U32.Max)
    }

    mtd signed(context: SplineContext)->s32 fail => unzigzag(try .number(context))
}

impl SplineSet
{
    internal mtd read(input: *BitInput, pixels: u64) fail
        where ends .curves
    {
        const ChannelUnits: [3] f32 = [0.0042, 0.075, 0.07]
        const WidthUnit = 0.3333_f32
        var reader = SplineReader{input: input, coding: try readEntropy(input, 6)}
        reader.run.state = try beginEntropy(input, ref reader.coding)
        reader.run.init(ref reader.coding, Swag.U32.Max, 0)
        let limit = Math.min(1_u64 << 20, pixels / 2)
        let count = cast(u64, try reader.number(.CurveCount)) + 1
        if count > limit
        {
            fail InvalidFormatError{"JPEG XL frame declares too many splines"}
        }

        var starts: Array!{#type [2] s64}
        var x, y:   s64
        for index in count
        {
            if index
            {
                x += try reader.signed(.Start)
                y += try reader.signed(.Start)
            }
            else
            {
                x = try reader.number(.Start)
                y = try reader.number(.Start)
            }

            if not isSplinePosition(x, y)
            {
                fail InvalidFormatError{"JPEG XL spline lies outside its valid range"}
            }

            starts.add([x, y])
        }

        let precision = try reader.signed(.Precision)
        let unit      = precision >= 0 ? 1 / (1 + 0.125_f32 * precision) : 1 - 0.125_f32 * precision
        var total     = count
        for start in starts
        {
            var curve: Spline
            let points = try reader.number(.PointCount)
            total += points
            if total > limit
            {
                fail InvalidFormatError{"JPEG XL splines declare too many control points"}
            }

            x = start[0]
            y = start[1]
            curve.points.add({cast(f32, x), cast(f32, y)})
            var dx, dy: s64
            for _ in points
            {
                dx += try reader.signed(.Point)
                dy += try reader.signed(.Point)
                x  += dx
                y  += dy
                if not isSplinePosition(dx, dy) or not isSplinePosition(x, y)
                {
                    fail InvalidFormatError{"JPEG XL spline lies outside its valid range"}
                }

                if not dx and not dy
                {
                    fail InvalidFormatError{"JPEG XL spline repeats a control point"}
                }

                curve.points.add({cast(f32, x), cast(f32, y)})
            }

            for c in 4
            {
                let scale = unit * (c < 3 ? ChannelUnits[c] : WidthUnit)
                for i in 32
                {
                    let value = cast(f32, try reader.signed(.Frequency)) * scale * (i ? 1_f32 : Math.ConstF32.Sqrt2 / 2)
                    if c < 3
                    {
                        curve.colors[c][i] = value
                    }
                    else
                    {
                        curve.widths[i] = value
                    }
                }
            }

            .curves.add(#move curve)
        }

        try finishEntropy(reader.run.state, ref reader.coding)
    }

    internal mtd draw(planes: *ColorPlanes, ratios: [2] f32) fail
    {
        let area   = cast(u64, (deref planes)[0].width) * (deref planes)[0].height
        var budget = Math.min(16 * area + 65536, 1_u64 << 30)
        for ref curve in .curves
        {
            let lines  = subdivide(curve.points.toSlice())
            let dots   = try placeDots(lines.toSlice(), budget)
            let length = cast(f32, dots.count - 2) + dots[dots.count - 1].weight
            if length <= 0
            {
                continue
            }

            for dot, index in dots
            {
                let position = 31 * Math.min(cast(f32, index) / length, 1_f32)
                let sigma    = evaluateFrequencies(ref curve.widths, position)
                let luma     = evaluateFrequencies(ref curve.colors[1], position)
                let color    = [evaluateFrequencies(ref curve.colors[0], position) + ratios[0] * luma,
                                luma,
                                evaluateFrequencies(ref curve.colors[2], position) + ratios[1] * luma]
                try drawDot(planes, dot, color, sigma, ref budget)
            }
        }
    }
}

func drawDot(planes: *ColorPlanes, dot: SplineDot, color: [3] f32, sigma: f32, budget: *u64) fail
{
    var cost   = 4_u64
    let usable = sigma != 0 and Math.isFinite(sigma) and Math.isFinite(1 / sigma)
    var reach: f32
    if usable
    {
        var strongest = 0.01_f32
        for value in color
        {
            strongest = Math.max(strongest, Math.abs(value * dot.weight))
        }

        const Falloff = 5 * 2.302585092994_f32
        reach = Math.sqrt(2 * sigma * sigma * (Falloff + Math.log(strongest)))
        let side = 2 * reach + 2
        if not (side < 32768)
        {
            fail InvalidFormatError{"JPEG XL splines cover too many pixels"}
        }

        cost = cast(u64, side * side)
    }

    if cost >= deref budget
    {
        fail InvalidFormatError{"JPEG XL splines cover too many pixels"}
    }

    deref budget -= cost
    if not usable
    {
        return
    }

    let width  = cast(f32, (deref planes)[0].width)
    let height = cast(f32, (deref planes)[0].height)
    let left   = cast(u32, Math.clamp(dot.center.x - reach + 0.5, 0_f32, width))
    let right  = cast(u32, Math.clamp(dot.center.x + reach + 1.5, 0_f32, width))
    let top    = cast(u32, Math.clamp(dot.center.y - reach + 0.5, 0_f32, height))
    let bottom = cast(u32, Math.clamp(dot.center.y + reach + 1.5, 0_f32, height))
    let scale  = 0.25_f32 * sigma * dot.weight
    for y in top until bottom
    {
        let first  = (deref planes)[0].row(y)
        let second = (deref planes)[1].row(y)
        let third  = (deref planes)[2].row(y)
        let dy     = cast(f32, y) - dot.center.y
        for x in left until right
        {
            const Margin = 0.353553391_f32
            let dx       = cast(f32, x) - dot.center.x
            let distance = Math.sqrt(dx * dx + dy * dy) * 0.5
            let profile  = errorFunction((distance + Margin) / sigma) - errorFunction((distance - Margin) / sigma)
            let strength = scale * profile * profile
            first[x]  += color[0] * strength
            second[x] += color[1] * strength
            third[x]  += color[2] * strength
        }
    }
}
