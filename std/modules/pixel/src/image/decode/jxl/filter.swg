//! Format: JPEG XL reconstruction filters.
//! Role: Applies the smoothing kernel, the edge-preserving filter, and chroma upsampling.

#global #[Swag.StrictSafety]
#global namespace Jxl
#global private
#global #[Swag.Safety(.NaN, false)]

using Core.Math.Simd, Core.Math
using Swag, Core

enum FilterStage
{
    Smooth
    WideEdge
    CrossEdge
    NearEdge
}

// Blocks whose filter strength is negligible keep their samples.
const MinimumInverseSigma = -3.90524291751269967_f32
internal const InverseSigmaNumerator = -1.1715728752538099024_f32

struct FilterWork
{
    stage: FilterStage

    #[Swag.View]
    filter: *const FrameFilter

    #[Swag.View]
    sigma:   *const FloatPlane
    kernels: [3][3] f32

    // Rows around each lane, copied before any lane changes them.
    #[Swag.View]
    rings: [..] const ([3] RowRing) = []
}

// Rows of each plane from top to bottom. The sample 0 comes after `RingPadding` mirrored ones.
alias RingRows = [3][7] [..] const f32

#[Swag.Inline]
func loadAt(line: [..] const f32, x: u32)->F32x4 => Slice.loadAt!{F32x4}(line, x)

const BorderDistance: [2][8] u8 = [[1, 0, 0, 0, 0, 0, 0, 1], [1, 1, 1, 1, 1, 1, 1, 1]]

#[Swag.Inline]
func edgeWeight(distance, strength: F32x4)->F32x4
{
    return Math.max(distance * strength + Simd.splat(1_f32), Simd.splat(0_f32))
}

func smoothRow(work: *const FilterWork, colors: *const ColorRows, rows: *const RingRows, y, width: u32)
{
    for c in 3_u32
    {
        let top    = (deref rows)[c][0]
        let middle = (deref rows)[c][1]
        let bottom = (deref rows)[c][2]
        let target = colors.row(c, y)
        let center = Simd.splat(work.kernels[c][0])
        let side   = Simd.splat(work.kernels[c][1])
        let corner = Simd.splat(work.kernels[c][2])
        var x: u32
        while x < width
        {
            let at      = x + RingPadding
            let sides   = loadAt(middle, at - 1) + loadAt(middle, at + 1) + loadAt(top, at) + loadAt(bottom, at)
            let corners = loadAt(top, at - 1) + loadAt(top, at + 1) + loadAt(bottom, at - 1) + loadAt(bottom, at + 1)
            Slice.storeAt(target, x, loadAt(middle, at) * center + sides * side + corners * corner)
            x += 4
        }
    }
}

struct EdgeSum
{
    weight: F32x4
    colors: [3] F32x4
}

#[Swag.Inline]
func accumulate(sum: *EdgeSum, rows: *const RingRows, line, x: u32, weight: F32x4)
{
    sum.weight += weight
    for c in 3_u32
    {
        sum.colors[c] += weight * loadAt((deref rows)[c][line], x)
    }
}

#[Swag.Inline]
func difference(a: [..] const f32, x: u32, b: [..] const f32, y: u32)->F32x4 => Math.abs(loadAt(a, x) - loadAt(b, y))

func filterWide(sum: *EdgeSum, rows: *const RingRows, x: u32, scales: *const ([3] F32x4), strength: F32x4)
{
    const Offsets: [12][2] s8 = [[-2, 0], [-1, -1], [-1, 0], [-1, 1], [0, -2], [0, -1], [0, 1], [0, 2], [1, -1], [1, 0], [1, 1], [2, 0]]
    const Cross:   [5][2] s8  = [[0, 0], [-1, 0], [0, -1], [1, 0], [0, 1]]
    for offset in Offsets
    {
        let dy = cast(s32, offset[0])
        let dx = cast(s32, offset[1])
        var distance: F32x4
        for c in 3_u32
        {
            var partial: F32x4
            for step in Cross
            {
                let line = 3 + cast(s32, step[0])
                let at   = cast(s32, x) + step[1]
                partial += difference((deref rows)[c][line], cast(u32, at), (deref rows)[c][line + dy], cast(u32, at + dx))
            }

            distance += partial * (deref scales)[c]
        }

        let weight = edgeWeight(distance, strength)
        sum.weight += weight
        for c in 3_u32
        {
            sum.colors[c] += weight * loadAt((deref rows)[c][3 + dy], cast(u32, cast(s32, x) + dx))
        }
    }
}

func filterCross(sum: *EdgeSum, rows: *const RingRows, x: u32, scales: *const ([3] F32x4), strength: F32x4)
{
    var up, left, right, down: F32x4
    for c in 3_u32
    {
        // Each distance compares two crosses of five samples. Neighboring crosses share differences.
        let a           = (deref rows)[c][0]
        let b           = (deref rows)[c][1]
        let m           = (deref rows)[c][2]
        let d           = (deref rows)[c][3]
        let e           = (deref rows)[c][4]
        let middleUp    = difference(m, x, b, x)
        let middleDown  = difference(m, x, d, x)
        let middleLeft  = difference(m, x, m, x - 1)
        let middleRight = difference(m, x, m, x + 1)
        let scale       = (deref scales)[c]
        let upSum       = difference(a, x, b, x) + difference(b, x - 1, m, x - 1) + middleUp + difference(b, x + 1, m, x + 1) + middleDown
        let downSum     = difference(e, x, d, x) + difference(d, x - 1, m, x - 1) + middleDown + difference(d, x + 1, m, x + 1) + middleUp
        let leftSum     = difference(b, x - 1, b, x) + difference(m, x - 2, m, x - 1) + middleLeft + middleRight + difference(d, x - 1, d, x)
        let rightSum    = difference(b, x + 1, b, x) + difference(m, x + 2, m, x + 1) + middleRight + middleLeft + difference(d, x + 1, d, x)
        up    += upSum * scale
        down  += downSum * scale
        left  += leftSum * scale
        right += rightSum * scale
    }

    accumulate(sum, rows, 1, x, edgeWeight(up, strength))
    accumulate(sum, rows, 2, x - 1, edgeWeight(left, strength))
    accumulate(sum, rows, 2, x + 1, edgeWeight(right, strength))
    accumulate(sum, rows, 3, x, edgeWeight(down, strength))
}

#[Swag.Inline]
func filterNear(sum: *EdgeSum, rows: *const RingRows, x: u32, scales: *const ([3] F32x4), strength: F32x4)
{
    const Offsets: [4][2] s32 = [[0, 0], [1, -1], [1, 1], [2, 0]]
    for offset in Offsets
    {
        var distance: F32x4
        var near:     [3] F32x4
        for c in 3_u32
        {
            near[c]  = loadAt((deref rows)[c][offset[0]], cast(u32, cast(s32, x) + offset[1]))
            distance += Math.abs(near[c] - loadAt((deref rows)[c][1], x)) * (deref scales)[c]
        }

        let weight = edgeWeight(distance, strength)
        sum.weight += weight
        for c in 3_u32
        {
            sum.colors[c] += weight * near[c]
        }
    }
}

func filterEdgeRow!{Stage: FilterStage}(work: *const FilterWork, colors: *const ColorRows, rows: *const RingRows, y, width: u32)
{
    const Border = Stage == .WideEdge ? 3_u32 : (Stage == .CrossEdge ? 2_u32 : 1_u32)
    let filter = work.filter
    let base   = 1.65_f32 * (Stage == .WideEdge ? filter.firstScale : (Stage == .NearEdge ? filter.lastScale : 1))
    let outer  = (y & 7) == 0 or (y & 7) == 7
    var factors: [8] f32
    for ref factor, i in factors
    {
        deref factor = BorderDistance[cast(u32, outer)][i] ? base * filter.borderScale : base
    }

    let scales: [3] F32x4 = [Simd.splat(filter.channelScale[0]), Simd.splat(filter.channelScale[1]), Simd.splat(filter.channelScale[2])]
    let sigma = work.sigma.row(y / 8)
    let red   = colors.row(0, y)
    let green = colors.row(1, y)
    let blue  = colors.row(2, y)
    let one   = Simd.splat(1_f32)
    var x:      u32
    while x < width
    {
        let at      = x + RingPadding
        let inverse = sigma[x / 8]
        if inverse < MinimumInverseSigma
        {
            Slice.storeAt(red, x, loadAt((deref rows)[0][Border], at))
            Slice.storeAt(green, x, loadAt((deref rows)[1][Border], at))
            Slice.storeAt(blue, x, loadAt((deref rows)[2][Border], at))
            x += 4
            continue
        }

        let strength = Slice.loadAt!{F32x4}(factors, x & 7) * Simd.splat(inverse)
        var sum      = EdgeSum{weight: one}
        for c in 3_u32
        {
            sum.colors[c] = loadAt((deref rows)[c][Border], at)
        }

        #static switch Stage
        {
        case .WideEdge:  filterWide(ref sum, rows, at, ref scales, strength)
        case .CrossEdge: filterCross(ref sum, rows, at, ref scales, strength)
        default:         filterNear(ref sum, rows, at, ref scales, strength)
        }

        let scale = one / sum.weight
        Slice.storeAt(red, x, sum.colors[0] * scale)
        Slice.storeAt(green, x, sum.colors[1] * scale)
        Slice.storeAt(blue, x, sum.colors[2] * scale)
        x += 4
    }
}

impl FilterWork
{
    internal mtd const runLane(colors: *const ColorRows)
    {
        let width = colors.width
        var rings = .rings[colors.lane]
        for y in colors.start until colors.end
        {
            rings[0].advance(colors.first, y)
            rings[1].advance(colors.second, y)
            rings[2].advance(colors.third, y)
            let rows: RingRows = [rings[0].window(y), rings[1].window(y), rings[2].window(y)]
            switch .stage
            {
            case .Smooth:    smoothRow(me, colors, ref rows, y, width)
            case .WideEdge:  filterEdgeRow!{FilterStage.WideEdge}(me, colors, ref rows, y, width)
            case .CrossEdge: filterEdgeRow!{FilterStage.CrossEdge}(me, colors, ref rows, y, width)
            case .NearEdge:  filterEdgeRow!{FilterStage.NearEdge}(me, colors, ref rows, y, width)
            }
        }
    }
}

func runFilter(plan: *const FilterWork, colors: *ColorPlanes, border: u32)
    where lends colors
{
    let width  = (deref colors)[0].width
    let height = (deref colors)[0].height
    let lanes  = groupLanes(cast(u64, width) * height, Math.max(height / 32, 1))
    let rows   = rowsByLane(height, lanes)
    var rings: Array!{#type [3] RowRing}
    rings.resize(divideUp(height, rows))
    for ref lane, index in rings
    {
        let start = cast(u32, index) * rows
        for ref ring, c in deref lane
        {
            let plane = ref (deref colors)[c]
            deref ring = openRing(plane.samples.toSlice(), plane.stride, width, height, start, Math.min(start + rows, height), border)
        }
    }

    let work = FilterWork{plan.stage, plan.filter, plan.sigma, plan.kernels, rings.toSlice()}
    runColorLanes!{FilterWork}(ref work, colors, lanes)
}

internal func filterFrame(planes: *ColorPlanes, filter: *const FrameFilter, sigma: *const FloatPlane)
    where lends planes
{
    var work = FilterWork{stage: .Smooth, filter: filter, sigma: sigma}
    if filter.smooth
    {
        for c in 3_u32
        {
            let side   = filter.smoothing[c][0]
            let corner = filter.smoothing[c][1]
            let scale  = 1 / (1 + 4 * (side + corner))
            work.kernels[c] = [scale, side * scale, corner * scale]
        }

        runFilter(ref work, planes, 1)
    }

    if filter.iterations >= 3
    {
        work.stage = .WideEdge
        runFilter(ref work, planes, 3)
    }

    if filter.iterations >= 1
    {
        work.stage = .CrossEdge
        runFilter(ref work, planes, 2)
    }

    if filter.iterations >= 2
    {
        work.stage = .NearEdge
        runFilter(ref work, planes, 1)
    }
}

// Doubles a subsampled chroma plane, weighting the nearest sample three times more than the next one.
internal func doubleChroma(source: *const FloatPlane, width, height: u32, horizontal: bool)->FloatPlane
{
    var result = makePlane(width, height)
    for y in height
    {
        let target = result.row(y)
        if horizontal
        {
            let line = source.row(y)
            for x in width
            {
                let near = x / 2
                let far  = mirror(cast(s32, near) + (x & 1 ? 1 : -1), source.width)
                target[x] = line[near] * 0.75 + line[far] * 0.25
            }
        }
        else
        {
            let near = source.row(y / 2)
            let far  = source.row(mirror(cast(s32, y / 2) + (y & 1 ? 1 : -1), source.height))
            for x in width
            {
                target[x] = near[x] * 0.75 + far[x] * 0.25
            }
        }
    }

    return #move result
}
