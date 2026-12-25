//! Format: JPEG XL reconstruction filters.
//! Role: Applies the smoothing kernel, the edge-preserving filter, and chroma upsampling.

#global namespace Jxl
#global private
#global #[Swag.Safety(.NaN, false)]

using Core.Math.Simd, Core.Math
using Swag, Core

internal alias ColorPlanes = [3] FloatPlane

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
    stage:   FilterStage
    filter:  *const FrameFilter
    planes:  *ColorPlanes
    sigma:   *const FloatPlane
    kernels: [3][3] f32
}

alias RingRows = [3][7] [*] const f32

const BorderDistance: [2][8] u8 = [[1, 0, 0, 0, 0, 0, 0, 1], [1, 1, 1, 1, 1, 1, 1, 1]]

#[Swag.Inline]
func edgeWeight(distance, strength: F32x4)->F32x4
{
    return Math.max(distance * strength + Simd.splat(1_f32), Simd.splat(0_f32))
}

func smoothRow(work: *const FilterWork, rows: *const RingRows, y, width: u32)
{
    for c in 3_u32
    {
        let top    = (deref rows)[c][0]
        let middle = (deref rows)[c][1]
        let bottom = (deref rows)[c][2]
        let target = (deref work.planes)[c].row(y)
        let center = Simd.splat(work.kernels[c][0])
        let side   = Simd.splat(work.kernels[c][1])
        let corner = Simd.splat(work.kernels[c][2])
        var x: u32
        while x < width
        {
            let sides   = Simd.load(middle + x - 1) + Simd.load(middle + x + 1) + Simd.load(top + x) + Simd.load(bottom + x)
            let corners = Simd.load(top + x - 1) + Simd.load(top + x + 1) + Simd.load(bottom + x - 1) + Simd.load(bottom + x + 1)
            Simd.store(target + x, Simd.load(middle + x) * center + sides * side + corners * corner)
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
func accumulate(sum: *EdgeSum, rows: *const RingRows, line: u32, x: s32, weight: F32x4)
{
    sum.weight += weight
    for c in 3_u32
    {
        sum.colors[c] += weight * Simd.load((deref rows)[c][line] + x)
    }
}

#[Swag.Inline]
func difference(a, b: [*] const f32)->F32x4 => Math.abs(Simd.load(a) - Simd.load(b))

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
                let a    = (deref rows)[c][line] + x + step[1]
                let b    = (deref rows)[c][line + dy] + x + step[1] + dx
                partial += difference(a, b)
            }

            distance += partial * (deref scales)[c]
        }

        let weight = edgeWeight(distance, strength)
        sum.weight += weight
        for c in 3_u32
        {
            sum.colors[c] += weight * Simd.load((deref rows)[c][3 + dy] + x + dx)
        }
    }
}

func filterCross(sum: *EdgeSum, rows: *const RingRows, x: u32, scales: *const ([3] F32x4), strength: F32x4)
{
    var up, left, right, down: F32x4
    for c in 3_u32
    {
        // Each distance compares two crosses of five samples. Neighboring crosses share differences.
        let a           = (deref rows)[c][0] + x
        let b           = (deref rows)[c][1] + x
        let m           = (deref rows)[c][2] + x
        let d           = (deref rows)[c][3] + x
        let e           = (deref rows)[c][4] + x
        let middleUp    = difference(m, b)
        let middleDown  = difference(m, d)
        let middleLeft  = difference(m, m - 1)
        let middleRight = difference(m, m + 1)
        let scale       = (deref scales)[c]
        let upSum       = difference(a, b) + difference(b - 1, m - 1) + middleUp + difference(b + 1, m + 1) + middleDown
        let downSum     = difference(e, d) + difference(d - 1, m - 1) + middleDown + difference(d + 1, m + 1) + middleUp
        let leftSum     = difference(b - 1, b) + difference(m - 2, m - 1) + middleLeft + middleRight + difference(d - 1, d)
        let rightSum    = difference(b + 1, b) + difference(m + 2, m + 1) + middleRight + middleLeft + difference(d + 1, d)
        up    += upSum * scale
        down  += downSum * scale
        left  += leftSum * scale
        right += rightSum * scale
    }

    let center = cast(s32, x)
    accumulate(sum, rows, 1, center, edgeWeight(up, strength))
    accumulate(sum, rows, 2, center - 1, edgeWeight(left, strength))
    accumulate(sum, rows, 2, center + 1, edgeWeight(right, strength))
    accumulate(sum, rows, 3, center, edgeWeight(down, strength))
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
            near[c]  = Simd.load((deref rows)[c][offset[0]] + x + offset[1])
            distance += Math.abs(near[c] - Simd.load((deref rows)[c][1] + x)) * (deref scales)[c]
        }

        let weight = edgeWeight(distance, strength)
        sum.weight += weight
        for c in 3_u32
        {
            sum.colors[c] += weight * near[c]
        }
    }
}

func filterEdgeRow!{Stage: FilterStage}(work: *const FilterWork, rows: *const RingRows, y, width: u32)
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
    let one   = Simd.splat(1_f32)
    var x:      u32
    while x < width
    {
        let inverse = sigma[x / 8]
        if inverse < MinimumInverseSigma
        {
            for c in 3_u32
            {
                Simd.store((deref work.planes)[c].row(y) + x, Simd.load((deref rows)[c][Border] + x))
            }

            x += 4
            continue
        }

        let strength = Simd.load(factors.buffer + (x & 7)) * Simd.splat(inverse)
        var sum      = EdgeSum{weight: one}
        for c in 3_u32
        {
            sum.colors[c] = Simd.load((deref rows)[c][Border] + x)
        }

        #static switch Stage
        {
        case .WideEdge:  filterWide(ref sum, rows, x, ref scales, strength)
        case .CrossEdge: filterCross(ref sum, rows, x, ref scales, strength)
        default:         filterNear(ref sum, rows, x, ref scales, strength)
        }

        let scale = one / sum.weight
        for c in 3_u32
        {
            Simd.store((deref work.planes)[c].row(y) + x, sum.colors[c] * scale)
        }

        x += 4
    }
}

struct FilterStrip
{
    rings:      [3] RowRing
    start, end: u32
}

func filterStrip(work: *const FilterWork, strip: *FilterStrip)
{
    let width = (deref work.planes)[0].width
    for y in strip.start until strip.end
    {
        for c in 3_u32
        {
            strip.rings[c].advance(ref (deref work.planes)[c], y)
        }

        let rows: RingRows = [strip.rings[0].window(y), strip.rings[1].window(y), strip.rings[2].window(y)]

        switch work.stage
        {
        case .Smooth:    smoothRow(work, ref rows, y, width)
        case .WideEdge:  filterEdgeRow!{FilterStage.WideEdge}(work, ref rows, y, width)
        case .CrossEdge: filterEdgeRow!{FilterStage.CrossEdge}(work, ref rows, y, width)
        case .NearEdge:  filterEdgeRow!{FilterStage.NearEdge}(work, ref rows, y, width)
        }
    }
}

func runFilter(work: *const FilterWork, border: u32) fail
{
    let width  = (deref work.planes)[0].width
    let height = (deref work.planes)[0].height
    let lanes  = groupLanes(cast(u64, width) * height, Math.max(height / 32, 1))
    var strips: Array!{FilterStrip}
    strips.resize(lanes)
    for ref strip, lane in strips
    {
        strip.start = cast(u32, height * lane / lanes)
        strip.end   = cast(u32, height * (lane + 1) / lanes)
        for c in 3_u32
        {
            strip.rings[c].open(ref (deref work.planes)[c], strip.start, strip.end, border)
        }
    }

    var jobs: Swag.TaskGroup
    for lane in 1 until lanes
    {
        let strip = ref strips[lane]
        jobs.spawn(func|work, strip|() fail
        {
            filterStrip(work, strip)
        })
    }

    filterStrip(work, ref strips[0])
    try jobs.join()
}

internal func filterFrame(planes: *ColorPlanes, filter: *const FrameFilter, sigma: *const FloatPlane) fail
{
    var work = FilterWork{stage: .Smooth, filter: filter, planes: planes, sigma: sigma}
    if filter.smooth
    {
        for c in 3_u32
        {
            let side   = filter.smoothing[c][0]
            let corner = filter.smoothing[c][1]
            let scale  = 1 / (1 + 4 * (side + corner))
            work.kernels[c] = [scale, side * scale, corner * scale]
        }

        try runFilter(ref work, 1)
    }

    if filter.iterations >= 3
    {
        work.stage = .WideEdge
        try runFilter(ref work, 3)
    }

    if filter.iterations >= 1
    {
        work.stage = .CrossEdge
        try runFilter(ref work, 2)
    }

    if filter.iterations >= 2
    {
        work.stage = .NearEdge
        try runFilter(ref work, 1)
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
