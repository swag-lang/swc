//! Format: JPEG XL dequantization matrices.
//! Role: Reads or derives the frequency weights of every transform size.

#global #[Swag.StrictSafety]
#global namespace Jxl
#global private

using Swag, Core, Core.Errors

const MaximumBands = 17_u32

struct WeightBands
{
    count:  u32
    values: [3][MaximumBands] f32
}

enum MatrixMode
{
    Default
    Plain
    Pairs
    Quarters
    Halves
    Corners
    Bands
    Raw
}

struct MatrixRule
{
    mode:    MatrixMode
    bands:   WeightBands
    inner:   WeightBands     // 4x4 weights of the corner transforms.
    factors: [3][9] f32
}

const EightBands: [11][3][8] f32 = [
    [[3150, 0, -0.4, -0.4, -0.4, -2, 0, 0], [560, 0, -0.3, -0.3, -0.3, -0.3, 0, 0], [512, -2, -1, 0, -1, -2, 0, 0]],
    [[0, 0, 0, 0, 0, 0, 0, 0], [0, 0, 0, 0, 0, 0, 0, 0], [0, 0, 0, 0, 0, 0, 0, 0]],
    [[0, 0, 0, 0, 0, 0, 0, 0], [0, 0, 0, 0, 0, 0, 0, 0], [0, 0, 0, 0, 0, 0, 0, 0]],
    [[2200, 0, 0, 0, 0, 0, 0, 0], [392, 0, 0, 0, 0, 0, 0, 0], [112, -0.25, -0.25, -0.5, 0, 0, 0, 0]],
    [[8996.8725711814, -1.3000777393, -0.4942452982, -0.4390937744, -0.6350101832, -0.9017726405, -1.6162099239, 0],
     [3191.4836629684, -0.6742458210, -0.8074581342, -0.4492583748, -0.3586544098, -0.3132238911, -0.3761502531, 0],
     [1157.5040814548, -2.0531423165, -1.4, -0.5068713003, -0.4270873062, -1.4856834539, -4.9209142884, 0]],
    [[15718.4083098251, -1.025, -0.98, -0.9012, -0.4, -0.4881939546, -0.421064, -0.27],
     [7305.7636810695, -0.8041958212, -0.7633036457, -0.5566037999, -0.4978530465, -0.4369959268, -0.4018086652, -0.2732168312],
     [3803.5317372121, -3.0607335798, -2.0413270132, -2.0235650159, -0.5495389509, -0.4, -0.4, -0.3]],
    [[7240.7734393502, -0.7, -0.7, -0.2, -0.2, -0.2, -0.5, 0], [1448.1546878700, -0.5, -0.5, -0.5, -0.2, -0.2, -0.2, 0], [506.8541407545, -1.4, -0.2, -0.5, -0.5, -1.5, -3.6, 0]],
    [[16283.2494710648, -1.7812845336, -1.6309059012, -1.0382179034, -0.85, -0.7, -0.9, -1.2360638576],
     [5089.1575088492, -0.3200493914, -0.3536284992, -0.3034, -0.61, -0.5, -0.5, -0.6],
     [3397.7760327530, -0.3213273626, -0.3450761922, -0.7034, -0.9, -1, -1, -1.1754605576]],
    [[13844.9707644230, -0.971138, -0.658, -0.42026, -0.22712, -0.2206, -0.226, -0.6],
     [4798.9640842207, -0.6112530898, -0.8377078655, -0.7901486207, -0.2692727459, -0.3827276946, -0.2292422265, -0.2071909882],
     [1807.2369467609, -1.2, -1.2, -0.7, -0.7, -0.7, -0.4, -0.5]],
    [[2198.0505560163, -0.9626962302, -0.7619425302, -0.6551140670, 0, 0, 0, 0],
     [764.3655248643, -0.9263020088, -0.9675229603, -0.2784529086, 0, 0, 0, 0],
     [527.1075735875, -1.4594385811, -1.4500820940, -1.5843722511, 0, 0, 0, 0]],
    [[26629.0739220498, -1.025, -0.78, -0.65012, -0.1904157408, -0.2081939546, -0.421064, -0.3273384553],
     [9311.3238710010, -0.3041958212, -0.3633036457, -0.3566037999, -0.3443074455, -0.3369959268, -0.3018086652, -0.2732168312],
     [4992.2486445538, -1.2, -1.2, -0.8, -0.7, -0.7, -0.4, -0.5]]]

const DefaultBandCounts: [11] u8 = [6, 0, 0, 4, 7, 8, 7, 8, 8, 4, 8]
const LargeScales:       [6] f32 = [0.9, 0.65, 1.8, 1.3, 3.6, 2.6]
const ObliqueSeeds:      [3] f32 = [23629.0739220498, 8611.3238710010, 4492.2486445538]

const PlainFactors:  [3][3] f32 = [[280, 3160, 3160], [60, 864, 864], [18, 200, 200]]
const PairFactors:   [3][6] f32 = [[3840, 2560, 1280, 640, 480, 300], [960, 640, 320, 180, 140, 120], [640, 320, 128, 64, 32, 16]]
const CornerFactors: [3][9] f32 = [[3072, 3072, 256, 256, 256, 414, 0, 0, 0],
                                   [1024, 1024, 50, 50, 50, 58, 0, 0, 0],
                                   [384, 384, 12, 12, 12, 22, -0.25, -0.25, -0.25]]

const MatrixQuarters = 3_u32
const MatrixHalves   = 9_u32
const MatrixCorners  = 10_u32
const MatrixLarge    = 11_u32

const MatrixRows:    [BlockMatrixCount] u8 = [1, 1, 1, 1, 2, 4, 1, 1, 2, 1, 1, 8, 4, 16, 8, 32, 16]
const MatrixColumns: [BlockMatrixCount] u8 = [1, 1, 1, 1, 2, 4, 2, 4, 4, 1, 1, 8, 8, 16, 16, 32, 32]

func defaultBands(kind: u32)->WeightBands
{
    let row    = Math.min(kind, 10)
    var result = WeightBands{count: DefaultBandCounts[row]}
    for channel in 3
    {
        for i in 8
        {
            result.values[channel][i] = EightBands[row][channel][i]
        }

        if kind >= MatrixLarge
        {
            // The oblique sizes only change the seeds of the square ones.
            let seed = (kind - MatrixLarge) & 1 ? ObliqueSeeds[channel] : EightBands[row][channel][0]
            result.values[channel][0] = seed * LargeScales[kind - MatrixLarge]
        }
    }

    return result
}

func defaultRule(kind: u32)->MatrixRule
{
    var result: MatrixRule
    for channel in 3
    {
        for i in 9
        {
            result.factors[channel][i] = 1
        }
    }

    switch kind
    {
    case Block8x8:
        result.mode = .Bands

    case BlockPlain:
        result.mode = .Plain
        for channel in 3
        {
            for i in 3
            {
                result.factors[channel][i] = PlainFactors[channel][i]
            }
        }

        return result

    case Block2x2:
        result.mode = .Pairs
        for channel in 3
        {
            for i in 6
            {
                result.factors[channel][i] = PairFactors[channel][i]
            }
        }

        return result

    case MatrixQuarters:
        result.mode = .Quarters

    case MatrixHalves:
        result.mode = .Halves

    case MatrixCorners:
        result.mode    = .Corners
        result.factors = CornerFactors
        result.bands   = defaultBands(MatrixHalves)
        result.inner   = defaultBands(MatrixQuarters)
        return result

    default:
        result.mode = .Bands
    }

    result.bands = defaultBands(kind)
    return result
}

const MinimumWeight = 1e-8_f32

func readBands(input: *BitInput)->WeightBands fail
{
    var result = WeightBands{count: 1 + try input.read(4)}
    for channel in 3
    {
        for i in result.count
        {
            result.values[channel][i] = try input.readHalf()
        }

        if result.values[channel][0] < MinimumWeight
        {
            fail InvalidFormatError{"JPEG XL dequantization band seed is too small"}
        }

        result.values[channel][0] *= 64
    }

    return result
}

func readFactors(input: *BitInput, rule: *MatrixRule, count, scaled: u32, nonzero: bool) fail
{
    for channel in 3
    {
        for i in count
        {
            let value = try input.readHalf()
            if nonzero and Math.abs(value) < MinimumWeight
            {
                fail InvalidFormatError{"JPEG XL dequantization factor is too small"}
            }

            rule.factors[channel][i] = i < scaled ? value * 64 : value
        }
    }
}

func expandBands(bands: *const WeightBands, rows, columns: u32)->Array!{f32} fail
{
    func factor(value: f32)->f32 => value > 0 ? 1 + value : 1 / (1 - value)

    var result: Array!{f32}
    result.reserve(3 * cast(u64, rows) * columns)
    for channel in 3
    {
        var steps: [MaximumBands + 1] f32
        steps[0] = bands.values[channel][0]
        for i in 1 until bands.count
        {
            steps[i] = steps[i - 1] * factor(bands.values[channel][i])
            if steps[i] < MinimumWeight
            {
                fail InvalidFormatError{"JPEG XL dequantization bands vanish"}
            }
        }

        let scale = (cast(f32, bands.count) - 1) / (1.41421356237_f32 + 1e-6_f32)
        for y in rows
        {
            let dy = cast(f32, y) * scale / cast(f32, rows - 1)
            for x in columns
            {
                let dx       = cast(f32, x) * scale / cast(f32, columns - 1)
                let position = Math.sqrt(dx * dx + dy * dy)
                if bands.count == 1
                {
                    result.add(steps[0])
                    continue
                }

                let index = Math.min(cast(u32, position), bands.count - 2)
                result.add(steps[index] * Math.pow(steps[index + 1] / steps[index], position - cast(f32, index)))
            }
        }
    }

    return #move result
}

func expandCorners(rule: *const MatrixRule, weights: [..] f32) fail
{
    const Frequencies: [16] f32 = [0, 0, 0.8517778890, 5.3777843651, 0, 0, 4.7347479045, 5.4492453817,
                                   1.6598270267, 4, 7.2757490968, 10.4232276325, 2.6629322861, 7.6306577837, 8.9623886082, 12.9716620257]
    const Low  = 0.8517778890_f32
    const High = 12.9716620257_f32 - 0.8517778890_f32 + 1e-6_f32
    let halves   = try expandBands(ref rule.bands, 4, 8)
    let quarters = try expandBands(ref rule.inner, 4, 4)
    for channel in 3
    {
        let source = rule.factors[channel][0 to]
        let target = weights[channel * 64 until (channel + 1) * 64]
        var steps: [4] f32
        steps[0] = source[5]
        for i in 1 until 4
        {
            let value = source[5 + i]
            steps[i] = steps[i - 1] * (value > 0 ? 1 + value : 1 / (1 - value))
        }

        for step in steps where step < MinimumWeight
        {
            fail InvalidFormatError{"JPEG XL corner dequantization bands vanish"}
        }

        target[0]  = 1
        target[8]  = source[0]
        target[1]  = source[1]
        target[16] = source[2]
        target[2]  = source[3]
        target[18] = source[4]
        for y in 4_u32
        {
            for x in 4_u32
            {
                if x >= 2 or y >= 2
                {
                    let position = (Frequencies[y * 4 + x] - Low) * 3 / High
                    let index    = Math.min(cast(u32, position), 2)
                    target[y * 16 + x * 2] = steps[index] * Math.pow(steps[index + 1] / steps[index], position - cast(f32, index))
                }

                if x or y
                {
                    target[y * 16 + x * 2 + 1] = quarters[channel * 16 + y * 4 + x]
                }
            }

            for x in 8_u32 where x or y
            {
                target[y * 16 + 8 + x] = halves[channel * 32 + y * 8 + x]
            }
        }
    }
}

internal struct BlockMatrices
{
    rules:  Array!{MatrixRule}     // Empty when every matrix keeps its default.
    scales: [BlockMatrixCount] Array!{f32}
    steps:  Array!{s32}     // Integer divisors of the 8x8 transform, when the frame stores them.
    unit:   f32             // Scale of these divisors.
}

impl BlockMatrices
{
    internal mtd read(input: *BitInput, shared: *const ResidualPlan, firstStream: u32) fail
        where ends .rules
        where ends .steps
        where ends .scales
    {
        if try input.read(1)
        {
            return
        }

        const Modes: [8] MatrixMode = [.Default, .Plain, .Pairs, .Quarters, .Halves, .Corners, .Bands, .Raw]
        .rules.resize(BlockMatrixCount)
        for ref rule, kind in .rules
        {
            let small = MatrixRows[kind] == 1 and MatrixColumns[kind] == 1
            rule.mode = Modes[try input.read(3)]
            if not small and rule.mode != .Default and rule.mode != .Bands and rule.mode != .Raw
            {
                fail InvalidFormatError{"JPEG XL dequantization mode requires an 8x8 transform"}
            }

            switch rule.mode
            {
            case .Default:
                deref rule = defaultRule(cast(u32, kind))

            case .Plain:
                try readFactors(input, rule, 3, 3, true)

            case .Pairs:
                try readFactors(input, rule, 6, 6, true)

            case .Quarters:
                try readFactors(input, rule, 2, 0, true)
                rule.bands = try readBands(input)

            case .Halves:
                try readFactors(input, rule, 1, 0, true)
                rule.bands = try readBands(input)

            case .Corners:
                try readFactors(input, rule, 9, 6, false)
                rule.bands = try readBands(input)
                rule.inner = try readBands(input)

            case .Bands:
                rule.bands = try readBands(input)

            case .Raw:
                try .readRaw(input, shared, cast(u32, kind), firstStream + cast(u32, kind))
            }
        }
    }

    mtd readRaw(input: *BitInput, shared: *const ResidualPlan, kind, stream: u32) fail
    {
        let unit = try input.readHalf()
        if unit < MinimumWeight
        {
            fail InvalidFormatError{"JPEG XL raw dequantization unit is too small"}
        }

        var image = ModularImage{depth: 8}
        for _ in 3
        {
            image.addPlane(8 * cast(u32, MatrixRows[kind]), 8 * cast(u32, MatrixColumns[kind]))
        }

        try image.read(input, shared, stream)
        if kind == Block8x8
        {
            .unit = unit
            for plane in ref image.planes
            {
                .steps.add(plane.samples.toSlice())
            }
        }

        let target = ref .scales[kind]
        for plane in ref image.planes
        {
            for sample in plane.samples
            {
                if sample <= 0
                {
                    fail InvalidFormatError{"JPEG XL raw dequantization entry is not positive"}
                }

                target.add(unit * cast(f32, sample))
            }
        }
    }

    // Derives the multipliers of one matrix, three channels in a row.
    internal mtd prepare(kind: u32) fail
        where ends .scales
    {
        if .scales[kind].count
        {
            return
        }

        let rule    = .rules.count ? .rules[kind] : defaultRule(kind)
        let rows    = 8 * cast(u32, MatrixRows[kind])
        let columns = 8 * cast(u32, MatrixColumns[kind])
        var weights: Array!{f32}
        if rule.mode == .Bands
        {
            weights = try expandBands(ref rule.bands, rows, columns)
        }
        else
        {
            weights.resize(192)
        }

        switch rule.mode
        {
        case .Plain:
            for ref weight, i in weights
            {
                let position = i & 63
                let slot     = position == 1 or position == 8 ? 1_u32 : (position == 9 ? 2_u32 : 0_u32)
                deref weight = rule.factors[cast(u32, i) / 64][slot]
            }

        case .Pairs:
            for ref weight, i in weights
            {
                // Each doubling of the frequency has one weight for its two edges and one for its corner.
                let x     = cast(u32, i) & 7
                let y     = (cast(u32, i) / 8) & 7
                let level = 32 - Math.leadingZeros(x | y)
                let inner = level and (x >> (level - 1)) != 0 and (y >> (level - 1)) != 0
                deref weight = level ? rule.factors[cast(u32, i) / 64][2 * (level - 1) + cast(u32, inner)] : 1
            }

        case .Quarters:
            let source = try expandBands(ref rule.bands, 4, 4)
            for ref weight, i in weights
            {
                let index = cast(u32, i)
                deref weight = source[index / 64 * 16 + ((index / 16) & 3) * 4 + ((index / 2) & 3)]
            }

            for channel in 3_u32
            {
                weights[channel * 64 + 1] /= rule.factors[channel][0]
                weights[channel * 64 + 8] /= rule.factors[channel][0]
                weights[channel * 64 + 9] /= rule.factors[channel][1]
            }

        case .Halves:
            let source = try expandBands(ref rule.bands, 4, 8)
            for ref weight, i in weights
            {
                let index = cast(u32, i)
                deref weight = source[index / 64 * 32 + ((index / 16) & 3) * 8 + (index & 7)]
            }

            for channel in 3_u32
            {
                weights[channel * 64 + 8] /= rule.factors[channel][0]
            }

        case .Corners:
            try expandCorners(ref rule, weights.toSlice())

        default:
            break
        }

        for ref weight in weights
        {
            if not (deref weight >= MinimumWeight and deref weight < 1 / MinimumWeight)
            {
                fail InvalidFormatError{"JPEG XL dequantization weight is outside its valid range"}
            }

            deref weight = 1 / deref weight
        }

        .scales[kind] = #move weights
    }
}
