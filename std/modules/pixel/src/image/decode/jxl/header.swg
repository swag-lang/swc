#global #[Swag.StrictSafety]

//! Format: JPEG XL image and frame headers.
//! Role: Reads every declared field and derives the block and group layout of a frame.

#global namespace Jxl
#global private

using Swag, Core, Core.Errors

internal struct SampleDepth
{
    bits = 8_u32
    exponent: u32     // Zero for integer samples.
}

internal enum ExtraKind
{
    Alpha
    Depth
    Spot
    Selection
    Black
    Filter
    Thermal
    Optional
}

internal struct ExtraChannel
{
    kind:       ExtraKind
    depth:      SampleDepth
    shift:      u32
    associated: bool
    spot:       [4] f32
}

internal enum Transfer
{
    Srgb
    Gamma
    Bt709
    Dci
    Pq
    Hlg
}

internal struct ColorEncoding
{
    rgb      = true
    hasIcc:    bool
    transfer:  Transfer
    gamma:     u32      // Encoding exponent in units of 1e-7 for the Gamma transfer.
    standard = true     // sRGB primaries over D65.
    primaries: ColorPrimaries
}

internal impl ColorEncoding
{
    // Tells whether displaying the samples takes more than their own power curve or the sRGB curve.
    mtd const needsConversion()->bool
    {
        return not .hasIcc and ((.rgb and not .standard) or (.transfer != .Srgb and .transfer != .Gamma))
    }
}

internal struct Upsampling
{
    two, four, eight: Array!{f32}     // Empty for the predefined kernels.
}

internal const MaximumExtraChannels = 256_u32

internal struct ImageHeader
{
    width, height:       u32
    orientation = 1_u32
    preview:             [2] u32
    animated, timecodes: bool
    tickRate:            f64
    loops:               u32
    depth:               SampleDepth
    extras:              Array!{ExtraChannel}
    xyb         = true
    color:               ColorEncoding
    intensity   = 255_f32
    inverse:             [9] f32 = [11.031566901960783, -9.866943921568629, -0.16462299647058826,
                                    -3.254147380392157, 4.418770392156863, -0.16462299647058826,
                                    -3.6588512862745097, 2.7129230470588235, 1.9459282392156863]
    bias:     [3] f32 = [-0.0037930732552754493, -0.0037930732552754493, -0.0037930732552754493]
    rounding: [4] f32 = [0.94534992692664599, 0.92994550108251407, 0.950064896662656345, 0.145]
    kernels:  Upsampling
}

const EnumTiers:       [4] Tier = [{0, 0}, {0, 1}, {4, 2}, {6, 18}]
const IntegerTiers:    [4] Tier = [{0, 8}, {0, 10}, {0, 12}, {6, 1}]
const FloatTiers:      [4] Tier = [{0, 32}, {0, 16}, {0, 24}, {6, 1}]
const ShiftTiers:      [4] Tier = [{0, 0}, {0, 3}, {0, 4}, {3, 1}]
const NameTiers:       [4] Tier = [{0, 0}, {4, 0}, {5, 16}, {10, 48}]
const CoordinateTiers: [4] Tier = [{19, 0}, {19, 524288}, {20, 1048576}, {21, 2097152}]
const ExtraTiers:      [4] Tier = [{0, 0}, {0, 1}, {4, 2}, {12, 1}]

func readSize(input: *BitInput)->[2] u32 fail
{
    let small  = try input.read(1) != 0
    let height = small ? 8 * (1 + try input.read(5)) : 1 + try input.tier(SizeTiers)
    let ratio  = try input.read(3)
    if ratio
    {
        return [proportionalWidth(height, ratio), height]
    }

    let width = small ? 8 * (1 + try input.read(5)) : 1 + try input.tier(SizeTiers)
    return [width, height]
}

func proportionalWidth(height, ratio: u32)->u32
{
    const Numerators:   [7] u32 = [1, 12, 4, 3, 16, 5, 2]
    const Denominators: [7] u32 = [1, 10, 3, 2, 9, 4, 1]
    return cast(u32, cast(u64, height) * Numerators[ratio - 1] / Denominators[ratio - 1])
}

func readPreviewSize(input: *BitInput)->[2] u32 fail
{
    const BlockTiers: [4] Tier = [{0, 16}, {0, 32}, {5, 1}, {9, 33}]
    const SideTiers:  [4] Tier = [{6, 1}, {8, 65}, {10, 321}, {12, 1345}]
    let blocks = try input.read(1) != 0
    let height = blocks ? 8 * try input.tier(BlockTiers) : try input.tier(SideTiers)
    let ratio  = try input.read(3)
    if ratio
    {
        return [proportionalWidth(height, ratio), height]
    }

    return [blocks ? 8 * try input.tier(BlockTiers) : try input.tier(SideTiers), height]
}

func readDepth(input: *BitInput)->SampleDepth fail
{
    if not try input.read(1)
    {
        let bits = try input.tier(IntegerTiers)
        if bits > 31
        {
            fail InvalidFormatError{"JPEG XL integer sample depth is invalid"}
        }

        return {bits, 0}
    }

    let bits     = try input.tier(FloatTiers)
    let exponent = 1 + try input.read(4)
    if exponent < 2 or exponent > 8 or bits < exponent + 3 or bits > exponent + 24
    {
        fail InvalidFormatError{"JPEG XL floating-point sample depth is invalid"}
    }

    return {bits, exponent}
}

func readExtraChannel(input: *BitInput)->ExtraChannel fail
{
    if try input.read(1)
    {
        return {}
    }

    var result: ExtraChannel
    let kind = try input.tier(EnumTiers)
    if kind > 6 and kind != 16
    {
        fail UnsupportedFormatError{"JPEG XL extra channel kind is unknown"}
    }

    const Kinds: [7] ExtraKind = [.Alpha, .Depth, .Spot, .Selection, .Black, .Filter, .Thermal]
    result.kind  = kind == 16 ? .Optional : Kinds[kind]
    result.depth = try readDepth(input)
    result.shift = try input.tier(ShiftTiers)
    if result.shift > 3
    {
        fail InvalidFormatError{"JPEG XL extra channel subsampling is invalid"}
    }

    try input.skip(8 * try input.tier(NameTiers))
    switch result.kind
    {
    case .Alpha:
        result.associated = try input.read(1) != 0

    case .Spot:
        for ref component in result.spot
        {
            deref component = try input.readHalf()
        }

    case .Filter:
        const FilterTiers: [4] Tier = [{0, 1}, {2, 0}, {4, 3}, {8, 19}]
        discard try input.tier(FilterTiers)

    default:
        break
    }

    return result
}

func readColorEncoding(input: *BitInput)->ColorEncoding fail
{
    if try input.read(1)
    {
        return {}
    }

    func readChromaticity(input: *BitInput, target: *ColorPrimaries, index: u32) fail
    {
        target.x[index] = cast(f32, unzigzag(try input.tier(CoordinateTiers))) * 1e-6
        target.y[index] = cast(f32, unzigzag(try input.tier(CoordinateTiers))) * 1e-6
    }

    func setPrimaries(target: *ColorPrimaries, x, y: [3] f32)
    {
        for i in 3
        {
            target.x[i] = x[i]
            target.y[i] = y[i]
        }
    }

    var result: ColorEncoding
    result.hasIcc = try input.read(1) != 0
    let space = try input.tier(EnumTiers)
    if space > 1 and not (space == 3 and result.hasIcc)
    {
        fail UnsupportedFormatError{"JPEG XL display requires RGB or grayscale samples"}
    }

    result.rgb = space != 1
    if result.hasIcc
    {
        return result
    }

    let white = try input.tier(EnumTiers)
    result.standard  = white == 1
    result.primaries = SrgbPrimaries
    switch white
    {
    case 1:
        break

    case 2:
        try readChromaticity(input, ref result.primaries, 3)

    case 10:
        result.primaries.x[3] = 1.0 / 3
        result.primaries.y[3] = 1.0 / 3

    case 11:
        result.primaries.x[3] = 0.314
        result.primaries.y[3] = 0.351

    default:
        fail InvalidFormatError{"JPEG XL white point is unknown"}
    }

    if result.rgb
    {
        let primaries = try input.tier(EnumTiers)
        result.standard = result.standard and primaries == 1
        switch primaries
        {
        case 1:
            break

        case 2:
            for i in 3_u32
            {
                try readChromaticity(input, ref result.primaries, i)
            }

        case 9:
            setPrimaries(ref result.primaries, [0.708, 0.170, 0.131], [0.292, 0.797, 0.046])

        case 11:
            setPrimaries(ref result.primaries, [0.680, 0.265, 0.150], [0.320, 0.690, 0.060])

        default:
            fail InvalidFormatError{"JPEG XL primaries are unknown"}
        }
    }

    if try input.read(1)
    {
        result.transfer = .Gamma
        result.gamma    = try input.read(24)
        if result.gamma < 1220 or result.gamma > 10_000_000
        {
            fail InvalidFormatError{"JPEG XL transfer gamma is outside its valid range"}
        }
    }
    else
    {
        switch try input.tier(EnumTiers)
        {
        case 1:
            result.transfer = .Bt709

        case 8:
            result.transfer = .Gamma
            result.gamma    = 10_000_000     // Linear transfer, expressed as gamma one.

        case 13:
            result.transfer = .Srgb

        case 16:
            result.transfer = .Pq

        case 17:
            result.transfer = .Dci

        case 18:
            result.transfer = .Hlg

        default:
            fail InvalidFormatError{"JPEG XL transfer function is unknown"}
        }
    }

    discard try input.tier(EnumTiers)     // Rendering intent.
    return result
}

func skipExtensions(input: *BitInput) fail
{
    let present = try input.readWide()
    var bits: u64
    for i in 64_u64 where present >> i & 1
    {
        let size = try input.readWide()
        if size > input.remaining()
        {
            fail InvalidFormatError{"JPEG XL extension exceeds the codestream"}
        }

        bits += size
    }

    if bits > input.remaining()
    {
        fail InvalidFormatError{"JPEG XL extension exceeds the codestream"}
    }

    input.offset += bits
}

func readKernel(input: *BitInput, count: u32)->Array!{f32} fail
{
    var result: Array!{f32}
    result.reserve(count)
    for _ in count
    {
        result.add(try input.readHalf())
    }

    return #move result
}

internal func readImageHeader(input: *BitInput)->ImageHeader fail
{
    if try input.read(16) != 0x0AFF
    {
        fail InvalidFormatError{"JPEG XL codestream signature is invalid"}
    }

    let size   = try readSize(input)
    var result = ImageHeader{width: size[0], height: size[1]}
    if not try input.read(1)
    {
        let extended = try input.read(1) != 0
        if extended
        {
            result.orientation = 1 + try input.read(3)
            if try input.read(1)
            {
                discard try readSize(input)     // The raster still uses the stored dimensions.
            }

            if try input.read(1)
            {
                result.preview = try readPreviewSize(input)
            }

            if try input.read(1)
            {
                const NumeratorTiers:   [4] Tier = [{0, 100}, {0, 1000}, {10, 1}, {30, 1}]
                const DenominatorTiers: [4] Tier = [{0, 1}, {0, 1001}, {8, 1}, {10, 1}]
                const LoopTiers:        [4] Tier = [{0, 0}, {3, 0}, {16, 0}, {32, 0}]
                let numerator = try input.tier(NumeratorTiers)
                result.animated  = true
                result.tickRate  = cast(f64, numerator) / cast(f64, try input.tier(DenominatorTiers))
                result.loops     = try input.tier(LoopTiers)
                result.timecodes = try input.read(1) != 0
            }
        }

        result.depth = try readDepth(input)
        discard try input.read(1)     // Either modular word-size declaration.
        let extras = try input.tier(ExtraTiers)
        for _ in extras
        {
            result.extras.add(try readExtraChannel(input))
        }

        result.xyb   = try input.read(1) != 0
        result.color = try readColorEncoding(input)
        if extended and not try input.read(1)
        {
            result.intensity = try input.readHalf()
            discard try input.readHalf()     // Minimum luminance.
            discard try input.read(1)
            discard try input.readHalf()
            if result.intensity <= 0
            {
                fail InvalidFormatError{"JPEG XL intensity target is invalid"}
            }
        }

        try skipExtensions(input)
    }

    if not try input.read(1)
    {
        if result.xyb and not try input.read(1)
        {
            for ref value in result.inverse
            {
                deref value = try input.readHalf()
            }

            for ref value in result.bias
            {
                deref value = try input.readHalf()
            }

            for ref value in result.rounding
            {
                deref value = try input.readHalf()
            }
        }

        let custom = try input.read(3)
        if custom & 1
        {
            result.kernels.two = try readKernel(input, 15)
        }

        if custom & 2
        {
            result.kernels.four = try readKernel(input, 55)
        }

        if custom & 4
        {
            result.kernels.eight = try readKernel(input, 210)
        }
    }

    return #move result
}

internal enum FrameKind
{
    Regular
    LowFrequency
    Reference
    SkipProgressive
}

internal enum FrameColor
{
    Direct
    Xyb
    Ycbcr
}

internal enum BlendMode
{
    Replace
    Add
    Over
    WeightedAdd
    Multiply
}

internal struct BlendRule
{
    mode:          BlendMode
    alpha, source: u32
    clamped:       bool
}

internal struct PassLayout
{
    count = 1_u32
    steps:     u32
    shift:     [12] u32
    reduction: [4] u32
    last:      [4] u32
}

impl PassLayout
{
    // Returns the inclusive range of channel shifts carried by one pass.
    internal mtd const bracket(pass: u32)->struct {low, high: s32}
    {
        var high = 2_s32
        var low  = 3_s32
        for index in pass + 1
        {
            if index
            {
                high = low - 1
            }

            for step in .steps where .last[step] == index
            {
                low = cast(s32, 31 - Math.leadingZeros(.reduction[step]))
            }

            if index + 1 == .count
            {
                low = 0
            }
        }

        return {low, high}
    }
}

internal struct FrameFilter
{
    smooth                   = true
    smoothing:    [3][2] f32 = [[0.115169525, 0.061248592], [0.115169525, 0.061248592], [0.115169525, 0.061248592]]
    iterations               = 2_u32
    sharpness:    [8] f32    = [0, 1.0 / 7.0, 2.0 / 7.0, 3.0 / 7.0, 4.0 / 7.0, 5.0 / 7.0, 6.0 / 7.0, 1]
    channelScale: [3] f32    = [40, 5, 3.5]
    quantScale               = 0.46_f32
    firstScale               = 0.9_f32
    lastScale                = 6.5_f32
    borderScale              = 0.6666666666666666_f32
    modularSigma             = 1_f32
}

internal const FrameNoise       = 1_u64
internal const FramePatches     = 2_u64
internal const FrameSplines     = 16_u64
internal const FrameSharedLow   = 32_u64
internal const FrameUnsmoothLow = 128_u64

internal struct FrameHeader
{
    kind:            FrameKind
    modular:         bool
    flags:           u64
    color:           FrameColor
    chroma:          [3][2] u32     // Horizontal and vertical subsampling shifts of Cb, Y, and Cr.
    chromaMost:      [2] u32
    upsampling = 1_u32
    extraUpsampling: Array!{u32}
    groupShift = 1_u32
    xScale     = 3_u32
    bScale     = 2_u32
    passes:          PassLayout
    lowLevel:        u32
    cropped:         bool
    x, y:            s32
    width, height:   u32     // Rendered size before the low-frequency reduction.
    partial:         bool
    blend:           BlendRule
    extraBlends:     Array!{BlendRule}
    duration:        u32
    last       = true
    slot:            u32
    savesEarly:      bool
    name:            String
    filter:          FrameFilter

    // Derived layout, before upsampling.
    groupSide: u32
    codedWidth, codedHeight: u32
    blockWidth, blockHeight: u32
    groupColumns, groupRows: u32
    lowColumns, lowRows:     u32
}

impl FrameHeader
{
    internal mtd const groupCount()->u32       => .groupColumns * .groupRows
    internal mtd const lowCount()->u32         => .lowColumns * .lowRows
    internal mtd const isDisplayed()->bool     => .isVisible() and (.last or .duration != 0)
    internal mtd const isVisible()->bool       => .kind == .Regular or .kind == .SkipProgressive
    internal mtd const canBeReferenced()->bool => not .last and .kind != .LowFrequency and (not .duration or .slot != 0)
    internal mtd const usesFullChroma()->bool  => not .chromaMost[0] and not .chromaMost[1]

    internal mtd const needsBlending()->bool
    {
        if not .isVisible()
        {
            return false
        }

        var replaces = .blend.mode == .Replace
        for rule in .extraBlends
        {
            replaces = replaces and rule.mode == .Replace
        }

        return .cropped or not replaces
    }
}

const UnitTiers: [4] Tier = [{0, 1}, {0, 2}, {0, 4}, {0, 8}]

func readBlendRule(input: *BitInput, extras: u32, partial: bool)->BlendRule fail
{
    const ModeTiers:  [4] Tier = [{0, 0}, {0, 1}, {0, 2}, {2, 3}]
    const AlphaTiers: [4] Tier = [{0, 0}, {0, 1}, {0, 2}, {3, 3}]
    let mode = try input.tier(ModeTiers)
    if mode > 4
    {
        fail InvalidFormatError{"JPEG XL blend mode is invalid"}
    }

    const Modes: [5] BlendMode = [.Replace, .Add, .Over, .WeightedAdd, .Multiply]
    var result    = BlendRule{mode: Modes[mode]}
    let usesAlpha = extras != 0 and (result.mode == .Over or result.mode == .WeightedAdd)
    if usesAlpha
    {
        result.alpha = try input.tier(AlphaTiers)
        if result.alpha >= extras
        {
            fail InvalidFormatError{"JPEG XL blend alpha channel is invalid"}
        }
    }

    if usesAlpha or result.mode == .Multiply
    {
        result.clamped = try input.read(1) != 0
    }

    if result.mode != .Replace or partial
    {
        result.source = try input.read(2)
    }

    return result
}

func readFilter(input: *BitInput, modular: bool)->FrameFilter fail
{
    var result: FrameFilter
    if try input.read(1)
    {
        return result
    }

    result.smooth = try input.read(1) != 0
    if result.smooth and try input.read(1)
    {
        for ref channel in result.smoothing
        {
            (deref channel)[0] = try input.readHalf()
            (deref channel)[1] = try input.readHalf()
            if Math.abs(1 + 4 * ((deref channel)[0] + (deref channel)[1])) < 1e-8
            {
                fail InvalidFormatError{"JPEG XL smoothing kernel is degenerate"}
            }
        }
    }

    result.iterations = try input.read(2)
    if result.iterations
    {
        if not modular and try input.read(1)
        {
            for ref value in result.sharpness
            {
                deref value = try input.readHalf()
            }
        }

        if try input.read(1)
        {
            for ref value in result.channelScale
            {
                deref value = try input.readHalf()
            }

            discard try input.read(32)     // Two reserved flush thresholds.
        }

        if try input.read(1)
        {
            if not modular
            {
                result.quantScale = try input.readHalf()
            }

            result.firstScale  = try input.readHalf()
            result.lastScale   = try input.readHalf()
            result.borderScale = try input.readHalf()
        }

        if modular
        {
            result.modularSigma = try input.readHalf()
            if result.modularSigma < 1e-8
            {
                fail InvalidFormatError{"JPEG XL edge filter strength is invalid"}
            }
        }
    }

    try skipExtensions(input)
    return result
}

func readPasses(input: *BitInput)->PassLayout fail
{
    const PassTiers: [4] Tier = [{0, 1}, {0, 2}, {0, 3}, {3, 4}]
    const StepTiers: [4] Tier = [{0, 0}, {0, 1}, {0, 2}, {1, 3}]
    const LastTiers: [4] Tier = [{0, 0}, {0, 1}, {0, 2}, {3, 0}]
    var result = PassLayout{count: try input.tier(PassTiers)}
    if result.count == 1
    {
        return result
    }

    result.steps = try input.tier(StepTiers)
    if result.steps > result.count
    {
        fail InvalidFormatError{"JPEG XL progressive step count is invalid"}
    }

    for i in result.count - 1
    {
        result.shift[i] = try input.read(2)
    }

    for i in result.steps
    {
        result.reduction[i] = try input.tier(UnitTiers)
        if i and result.reduction[i] >= result.reduction[i - 1]
        {
            fail InvalidFormatError{"JPEG XL progressive reductions are not decreasing"}
        }
    }

    for i in result.steps
    {
        result.last[i] = try input.tier(LastTiers)
        if result.last[i] >= result.count or (i and result.last[i] <= result.last[i - 1])
        {
            fail InvalidFormatError{"JPEG XL progressive passes are not increasing"}
        }
    }

    return result
}

internal func divideUp(value, by: u32)->u32
    where never writes => cast(u32, (cast(u64, value) + by - 1) / by)

func layoutFrame(frame: *FrameHeader) fail
{
    let reduction = 1_u32 << (3 * frame.lowLevel)
    frame.width        = divideUp(frame.width, reduction)
    frame.height       = divideUp(frame.height, reduction)
    frame.groupSide    = 128_u32 << frame.groupShift
    frame.codedWidth   = divideUp(frame.width, frame.upsampling)
    frame.codedHeight  = divideUp(frame.height, frame.upsampling)
    frame.blockWidth   = divideUp(frame.codedWidth, 8_u32 << frame.chromaMost[0]) << frame.chromaMost[0]
    frame.blockHeight  = divideUp(frame.codedHeight, 8_u32 << frame.chromaMost[1]) << frame.chromaMost[1]
    frame.groupColumns = divideUp(frame.codedWidth, frame.groupSide)
    frame.groupRows    = divideUp(frame.codedHeight, frame.groupSide)
    frame.lowColumns   = divideUp(frame.blockWidth, frame.groupSide)
    frame.lowRows      = divideUp(frame.blockHeight, frame.groupSide)
    if cast(u64, frame.groupColumns) * frame.groupRows > 65536
    {
        fail UnsupportedFormatError{"JPEG XL frame exceeds the group count limit"}
    }
}

internal func readFrameHeader(input: *BitInput, image: *const ImageHeader, preview: bool)->FrameHeader fail
{
    let fullWidth  = preview ? image.preview[0] : image.width
    let fullHeight = preview ? image.preview[1] : image.height
    let extras     = cast(u32, image.extras.count)
    var result     = FrameHeader{color: image.xyb ? .Xyb : .Direct, width: fullWidth, height: fullHeight}
    if try input.read(1)
    {
        for extra in image.extras
        {
            result.extraUpsampling.add(1_u32 << extra.shift)
            result.extraBlends.add({})
        }

        result.xScale = image.xyb ? 3 : 2
        try layoutFrame(ref result)
        return #move result
    }

    const Kinds: [4] FrameKind = [.Regular, .LowFrequency, .Reference, .SkipProgressive]
    result.kind    = Kinds[try input.read(2)]
    result.modular = try input.read(1) != 0
    result.flags   = try input.readWide()
    if not image.xyb and try input.read(1)
    {
        result.color = .Ycbcr
    }

    let sharedLow = (result.flags & FrameSharedLow) != 0
    if not sharedLow
    {
        if result.color == .Ycbcr
        {
            const Shifts: [4][2] u32 = [[0, 0], [1, 1], [1, 0], [0, 1]]
            var factors: [3][2] u32
            for ref factor, c in factors
            {
                deref factor         = Shifts[try input.read(2)]
                result.chromaMost[0] = Math.max(result.chromaMost[0], factors[c][0])
                result.chromaMost[1] = Math.max(result.chromaMost[1], factors[c][1])
            }

            // The stream stores sampling factors, which are the complement of the shifts.
            for ref shift, c in result.chroma
            {
                (deref shift)[0] = result.chromaMost[0] - factors[c][0]
                (deref shift)[1] = result.chromaMost[1] - factors[c][1]
            }
        }

        result.upsampling = try input.tier(UnitTiers)
    }

    for extra in image.extras
    {
        let factor = sharedLow ? 1_u32 : (try input.tier(UnitTiers)) << extra.shift
        if factor > 8 or (not sharedLow and factor < result.upsampling)
        {
            fail InvalidFormatError{"JPEG XL extra channel upsampling is invalid"}
        }

        result.extraUpsampling.add(factor)
    }

    if result.modular
    {
        result.groupShift = try input.read(2)
    }
    else if result.color == .Xyb
    {
        result.xScale = try input.read(3)
        result.bScale = try input.read(3)
    }
    else
    {
        result.xScale = 2
    }

    if result.kind != .Reference
    {
        result.passes = try readPasses(input)
    }

    if result.kind == .LowFrequency
    {
        result.lowLevel   = 1 + try input.read(2)
        result.savesEarly = true
        result.last       = false
    }
    else
    {
        result.cropped = try input.read(1) != 0
        if result.cropped
        {
            const CropTiers: [4] Tier = [{8, 0}, {11, 256}, {14, 2304}, {30, 18688}]
            if result.isVisible()
            {
                result.x = unzigzag(try input.tier(CropTiers))
                result.y = unzigzag(try input.tier(CropTiers))
            }

            result.width  = try input.tier(CropTiers)
            result.height = try input.tier(CropTiers)
            if not result.width or not result.height
            {
                fail InvalidFormatError{"JPEG XL frame has an empty rectangle"}
            }

            result.partial = result.isVisible() and
                             (result.x > 0 or
                              result.y > 0 or
                              cast(s64, result.x) + result.width < fullWidth or
                              cast(s64, result.y) + result.height < fullHeight)
        }

        if result.isVisible()
        {
            result.blend = try readBlendRule(input, extras, result.partial)
            for _ in extras
            {
                result.extraBlends.add(try readBlendRule(input, extras, result.partial))
            }

            if image.animated
            {
                const DurationTiers: [4] Tier = [{0, 0}, {0, 1}, {8, 0}, {32, 0}]
                result.duration = try input.tier(DurationTiers)
                if image.timecodes
                {
                    discard try input.read(32)
                }
            }

            result.last = try input.read(1) != 0
        }

        if result.kind != .Regular
        {
            result.last = false
        }

        if not result.last
        {
            result.slot = try input.read(2)
        }

        if result.kind == .Reference or
           (result.canBeReferenced() and result.blend.mode == .Replace and not result.partial)
        {
            result.savesEarly = try input.read(1) != 0
        }
    }

    let nameLength = try input.tier(NameTiers)
    for _ in nameLength
    {
        result.name.append(cast(u8, try input.read(8)))
    }

    result.filter = try readFilter(input, result.modular)
    try skipExtensions(input)
    try layoutFrame(ref result)
    return #move result
}
