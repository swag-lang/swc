//! Format: JPEG XL upsampling.
//! Role: Enlarges planes with the predefined or transmitted interpolation kernels.

#global #[Swag.StrictSafety]
#global namespace Jxl
#global private
#global #[Swag.Safety(.NaN, false)]

using Core.Math.Simd, Core.Math
using Swag, Core

// Each kernel stores the upper triangle of a symmetric table.
const KernelTwo: [15] f32 = [
    -0.01716200, -0.03452303, -0.04022174, -0.02921014, -0.00624645, 0.14111091, 0.28896755, 0.00278718, -0.01610267, 0.56661550,
    0.03777607, -0.01986694, -0.03144731, -0.01185068, -0.00213539]

const KernelFour: [55] f32 = [
    -0.02419067, -0.03491987, -0.03693351, -0.03094285, -0.00529785, -0.01663432, -0.03556863, -0.03888905, -0.03516850, -0.00989469,
    0.23651958, 0.33392945, -0.01073543, -0.01313181, -0.03556694, 0.13048175, 0.40103025, 0.03951150, -0.02077584, 0.46914198,
    -0.00209270, -0.01484589, -0.04064806, 0.18942530, 0.56279892, 0.06674400, -0.02335494, -0.03551682, -0.00754830, -0.02267919,
    -0.02363578, 0.00315804, -0.03399098, -0.01359519, -0.00091653, -0.00335467, -0.01163294, -0.01610294, -0.00974088, -0.00191622,
    -0.01095446, -0.03198464, -0.04455121, -0.02799790, -0.00645912, 0.06390599, 0.22963888, 0.00630981, -0.01897349, 0.67537268,
    0.08483369, -0.02534994, -0.02205197, -0.01667999, -0.00384443]

const KernelEight: [210] f32 = [
    -0.02928613, -0.03706353, -0.03783812, -0.03324558, -0.00447632, -0.02519406, -0.03752601, -0.03901508, -0.03663285, -0.00646649,
    -0.02066407, -0.03838633, -0.04002101, -0.03900035, -0.00901973, -0.01626393, -0.03954148, -0.04046620, -0.03979621, -0.01224485,
    0.29895328, 0.35757708, -0.02447552, -0.01081748, -0.04314594, 0.23903219, 0.41119301, -0.00573046, -0.01450239, -0.04246845,
    0.17567618, 0.45220643, 0.02287757, -0.01936783, -0.03583255, 0.11572472, 0.47416733, 0.06284440, -0.02685066, 0.42720050,
    -0.02248939, -0.01155273, -0.04562755, 0.28689496, 0.49093869, -0.00007891, -0.01545926, -0.04562659, 0.21238920, 0.53980934,
    0.03369474, -0.02070211, -0.03866988, 0.14229550, 0.56593398, 0.08045181, -0.02888298, -0.03680918, -0.00542229, -0.02920477,
    -0.02788574, -0.02118180, -0.03942402, -0.00775547, -0.02433614, -0.03193943, -0.02030828, -0.04044014, -0.01074016, -0.01930822,
    -0.03620399, -0.01974125, -0.03919545, -0.01456093, -0.00045072, -0.00360110, -0.01020207, -0.01231907, -0.00638988, -0.00071592,
    -0.00279122, -0.00957115, -0.01288327, -0.00730937, -0.00107783, -0.00210156, -0.00890705, -0.01317668, -0.00813895, -0.00153491,
    -0.02128481, -0.04173044, -0.04831487, -0.03293190, -0.00525260, -0.01720322, -0.04052736, -0.05045706, -0.03607317, -0.00738030,
    -0.01341764, -0.03965629, -0.05151616, -0.03814886, -0.01005819, 0.18968273, 0.33063684, -0.01300105, -0.01372950, -0.04017465,
    0.13727832, 0.36402234, 0.01027890, -0.01832107, -0.03365072, 0.08734506, 0.38194295, 0.04338228, -0.02525993, 0.56408126,
    0.00458352, -0.01648227, -0.04887868, 0.24585519, 0.62026135, 0.04314807, -0.02213737, -0.04158014, 0.16637289, 0.65027023,
    0.09621636, -0.03101388, -0.04082742, -0.00904519, -0.02790922, -0.02117818, 0.00798662, -0.03995711, -0.01243427, -0.02231705,
    -0.02946266, 0.00992055, -0.03600283, -0.01684920, -0.00111684, -0.00411204, -0.01297130, -0.01723725, -0.01022545, -0.00165306,
    -0.00313110, -0.01218016, -0.01763266, -0.01125620, -0.00231663, -0.01374149, -0.03797620, -0.05142937, -0.03117307, -0.00581914,
    -0.01064003, -0.03608089, -0.05272168, -0.03375670, -0.00795586, 0.09628104, 0.27129991, -0.00353779, -0.01734151, -0.03153981,
    0.05686230, 0.28500998, 0.02230594, -0.02374955, 0.68214326, 0.05018048, -0.02320852, -0.04383616, 0.18459474, 0.71517975,
    0.10805613, -0.03263677, -0.03637639, -0.01394373, -0.02511203, -0.01728636, 0.05407331, -0.02867568, -0.01893131, -0.00240854,
    -0.00446511, -0.01636187, -0.02377053, -0.01522848, -0.00333334, -0.00819975, -0.02964169, -0.04499287, -0.02745350, -0.00612408,
    0.02727416, 0.19446600, 0.00159832, -0.02232473, 0.74982506, 0.11452620, -0.03348048, -0.01605681, -0.02070339, -0.00458223]

struct UpsampleWork
{
    #[Swag.View]
    source: *const FloatPlane

    // 25 weights for each output position within a source sample.
    #[Swag.View]
    weights: [..] const f32
    factor:  u32

    // Size and row of the enlarged plane.
    width, height, stride: u32
}

func expandKernel(kernels: *const Upsampling, factor: u32)->Array!{f32}
{
    var table = factor == 2 ? kernels.two.toSlice() : (factor == 4 ? kernels.four.toSlice() : kernels.eight.toSlice())
    if not table.count
    {
        table = factor == 2 ? KernelTwo[0 to] : (factor == 4 ? KernelFour[0 to] : KernelEight[0 to])
    }

    let half = factor / 2
    var result: Array!{f32}
    result.reserve(cast(u64, factor) * factor * 25)
    for oy in factor
    {
        for ox in factor
        {
            for iy in 5_u32
            {
                for ix in 5_u32
                {
                    // Positions in the second half mirror those of the first one.
                    let row    = oy < half ? oy * 5 + iy : (factor - 1 - oy) * 5 + 4 - iy
                    let column = ox < half ? ox * 5 + ix : (factor - 1 - ox) * 5 + 4 - ix
                    let low    = Math.min(row, column)
                    let high   = Math.max(row, column)
                    result.add(table[5 * half * low + high - low * (low + 1) / 2])
                }
            }
        }
    }

    return #move result
}

// Enlarges the source rows from `start` until `end`. `target` starts with the first row that they give.
func upsampleRows(work: *const UpsampleWork, target: [..] f32, start, end: u32)
{
    let source = work.source
    let factor = work.factor
    let stride = cast(u64, source.stride)
    let lines  = source.samples.toSlice()
    var ring   = openRing(lines, source.stride, source.width, source.height, start, end, 2)
    var scratch: Array!{f32}
    scratch.resizeUninitialized(stride * factor)
    let line = scratch.toSlice()
    for y in start until end
    {
        ring.advance(lines[start * stride to], y)
        let rows = ring.window(y)
        for oy in Math.min(factor, work.height - y * factor)
        {
            var x: u32
            while x < source.width
            {
                var samples: [25] F32x4
                var low  = Slice.loadAt!{F32x4}(rows[2], x + RingPadding)
                var high = low
                for iy in 5_u32
                {
                    for ix in 5_u32
                    {
                        let sample = Slice.loadAt!{F32x4}(rows[iy], x + ix + RingPadding - 2)
                        samples[iy * 5 + ix] = sample
                        low  = Math.min(low, sample)
                        high = Math.max(high, sample)
                    }
                }

                for ox in factor
                {
                    let first  = (oy * factor + ox) * 25
                    let kernel = work.weights[first until first + 25]
                    var sum: F32x4
                    for i in 25_u32
                    {
                        sum += samples[i] * Simd.splat(kernel[i])
                    }

                    sum = Math.min(Math.max(sum, low), high)
                    for i in 4_u32
                    {
                        line[(x + i) * factor + ox] = sum[i]
                    }
                }

                x += 4
            }

            let first = cast(u64, (y - start) * factor + oy) * work.stride
            Slice.copy(target[first until first + work.width], line[until work.width])
        }
    }
}

// Enlarges a plane to the given size, which can crop the last samples.
internal func upsample(source: *const FloatPlane, kernels: *const Upsampling, factor, width, height: u32)->FloatPlane
{
    let weights = expandKernel(kernels, factor)
    var result  = makePlane(width, height)
    let work    = UpsampleWork{source: source, weights: weights.toSlice(), factor: factor, width: width, height: height, stride: result.stride}
    let rows    = rowsByLane(source.height, groupLanes(cast(u64, width) * height, Math.max(source.height / 8, 1)))
    let parts   = Swag.partsOf(result.visible(), cast(u64, rows) * factor * result.stride)
    parallel for |const parts, const work, rows| lane in parts.count()
    {
        let start = cast(u32, lane) * rows
        upsampleRows(ref work, parts[lane], start, Math.min(start + rows, work.source.height))
    }

    return #move result
}
