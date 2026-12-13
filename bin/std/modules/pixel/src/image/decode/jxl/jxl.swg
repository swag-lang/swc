//! Format: JPEG XL codestreams and ISO/IEC 18181-2 containers.
//! Role: Reads modular grayscale and RGB still pictures and their frame directory.

#global namespace Jxl
#global private

using Swag, Core, Core.Errors

internal const Format: ImageFormat = {"JPEG XL", ".jxl"}

internal struct BitInput
{
    source: [..] const u8
    offset: u64
}

impl BitInput
{
    #[Swag.Inline]
    internal mtd remaining()->u64 => .source.count * 8 - .offset

    #[Swag.Inline]
    internal mtd peek(width: u32)->u32
    {
        let start     = .offset >> 3
        let phase     = cast(u32, .offset & 7)
        let need      = (phase + width + 7) >> 3
        let available = .source.count - start
        let input     = .source.buffer + start
        var word: u64
        if available >= 8
        {
            word = Math.littleEndianToNative(cast([*] const u64, input)[0])
        }
        else
        {
            for i in Math.min(available, need)
            {
                word |= cast(u64, input[i]) << (8 * i)
            }
        }

        return cast(u32, (word >> phase) & ((1_u64 << width) - 1))
    }

    #[Swag.Inline]
    internal mtd skip(width: u32) fail
    {
        if width > .remaining()
        {
            fail InvalidFormatError{"JPEG XL bitstream is truncated"}
        }

        .offset += width
    }

    #[Swag.Inline]
    internal mtd read(width: u32)->u32 fail
    {
        let value = .peek(width)
        try .skip(width)
        return value
    }

    internal mtd ensure(width, value: u32) fail
    {
        let actual = try .read(width)
        if actual != value
        {
            fail UnsupportedFormatError{"JPEG XL uses an unsupported modular still-image feature"}
        }
    }

    internal mtd align() fail
    {
        let padding = (8 - cast(u32, .offset & 7)) & 7
        if try .read(padding)
        {
            fail InvalidFormatError{"JPEG XL padding is nonzero"}
        }
    }

    internal mtd variable()->u32 fail
    {
        if not try .read(1)
        {
            return 0
        }

        let width = try .read(4)
        return (1_u32 << width) + try .read(width)
    }

    internal mtd tier(tiers: [..] const Tier)->u32 fail
    {
        let selection = tiers[try .read(2)]
        return selection.offset + try .read(selection.width)
    }
}

struct Dimensions
{
    width, height:      u32
    format:             PixelFormat
    samples:            SampleLayout
    mode:               AlphaMode
    gamma, orientation: u32
    hasIcc:             bool
}

func readSize(input: *BitInput)->[2] u32 fail
{
    let small  = try input.read(1) != 0
    let height = small ? 8 * (1 + try input.read(5)) : 1 + try input.tier(SizeTiers)
    let ratio  = try input.read(3)
    if not ratio
    {
        let width = small ? 8 * (1 + try input.read(5)) : 1 + try input.tier(SizeTiers)
        return [width, height]
    }

    const Numerators:   [7] u32 = [1, 12, 4, 3, 16, 5, 2]
    const Denominators: [7] u32 = [1, 10, 3, 2, 9, 4, 1]
    let width = cast(u64, height) * Numerators[ratio - 1] / Denominators[ratio - 1]
    return [cast(u32, width), height]
}

const EnumTiers: [4] Tier = [{0, 0}, {0, 1}, {4, 2}, {6, 18}]

struct ColorEncoding
{
    rgb = true
    gamma:  u32
    hasIcc: bool
}

func readColorEncoding(input: *BitInput)->ColorEncoding fail
{
    if try input.read(1)
    {
        return {}
    }

    let hasIcc = try input.read(1) != 0
    let color  = try input.tier(EnumTiers)
    if color > 1
    {
        fail UnsupportedFormatError{"JPEG XL modular display requires RGB or grayscale"}
    }

    if hasIcc
    {
        return {rgb: color == 0, hasIcc: true}
    }

    let white = try input.tier(EnumTiers)
    if white != 1
    {
        fail UnsupportedFormatError{"JPEG XL modular display requires D65 white"}
    }

    if color == 0 and try input.tier(EnumTiers) != 1
    {
        fail UnsupportedFormatError{"JPEG XL modular display requires sRGB primaries"}
    }

    var gamma: u32
    if try input.read(1)
    {
        gamma = try input.read(24)
        if not gamma or gamma > 10_000_000
        {
            fail InvalidFormatError{"JPEG XL transfer gamma is outside its valid range"}
        }
    }
    else
    {
        let transfer = try input.tier(EnumTiers)
        if transfer == 8
        {
            gamma = 10_000_000     // Linear transfer, expressed as gamma one.
        }
        else if transfer != 13
        {
            fail UnsupportedFormatError{"JPEG XL modular display requires the sRGB transfer"}
        }
    }

    discard try input.tier(EnumTiers)
    return {color == 0, gamma}
}

const DepthTiers: [4] Tier = [{0, 8}, {0, 10}, {0, 12}, {6, 1}]
const ShiftTiers: [4] Tier = [{0, 0}, {0, 3}, {0, 4}, {3, 1}]
const NameTiers:  [4] Tier = [{0, 0}, {4, 0}, {5, 16}, {10, 48}]

func readDepth(input: *BitInput)->u32 fail
{
    if try input.read(1)
    {
        fail UnsupportedFormatError{"JPEG XL floating-point samples are unsupported"}
    }

    let depth = try input.tier(DepthTiers)
    if depth > 16
    {
        fail UnsupportedFormatError{"JPEG XL integer sample depth exceeds sixteen bits"}
    }

    return depth
}

func readImageHeader(input: *BitInput)->Dimensions fail
{
    if try input.read(16) != 0x0AFF
    {
        fail InvalidFormatError{"JPEG XL codestream signature is invalid"}
    }

    let size = try readSize(input)
    try input.ensure(1, 0)     // Explicit metadata.
    let extra       = try input.read(1) != 0
    var orientation = 1_u32
    if extra
    {
        orientation = 1 + try input.read(3)
        if try input.read(1)
        {
            discard try readSize(input)     // The raster still uses the stored dimensions.
        }

        try input.ensure(2, 0)     // No preview or animation headers.
    }

    let depth = try readDepth(input)
    discard try input.read(1)     // Either modular word-size declaration.
    let extras = try input.read(2)
    if extras > 1
    {
        fail UnsupportedFormatError{"JPEG XL supports one straight alpha extra channel"}
    }

    let alpha      = extras == 1
    var alphaDepth = alpha ? 8_u32 : 0_u32
    var mode: AlphaMode
    if alpha and not try input.read(1)
    {
        if try input.tier(EnumTiers) != 0
        {
            fail UnsupportedFormatError{"JPEG XL extra channel must be alpha"}
        }

        alphaDepth = try readDepth(input)
        if try input.tier(ShiftTiers) != 0
        {
            fail UnsupportedFormatError{"JPEG XL subsampled alpha is unsupported"}
        }

        try input.skip(8 * try input.tier(NameTiers))
        mode = (try input.read(1)) ? .Premultiplied : .Straight
    }

    try input.ensure(1, 0)     // Color samples use their own color space.
    let color = try readColorEncoding(input)
    if extra
    {
        try input.ensure(1, 1)     // Default SDR tone mapping.
    }

    try input.ensure(2, 0)     // Image extensions.
    try input.ensure(1, 1)     // Default transform data.

    let wide                 = Math.max(depth, alphaDepth) > 8
    let channels             = (color.rgb ? 3_u32 : 1_u32) + extras
    let eight:   PixelFormat = color.rgb ? (alpha ? .RGBA8 : .RGB8) : (alpha ? .GrayAlpha8 : .Gray8)
    let sixteen: PixelFormat = color.rgb ? (alpha ? .RGBA16 : .RGB16) : (alpha ? .GrayAlpha16 : .Gray16)
    return {size[0], size[1], wide ? sixteen : eight, {channels, depth, alphaDepth, wide}, mode, color.gamma, orientation, color.hasIcc}
}

func readFrameHeader(input: *BitInput, alpha: bool)->u32 fail
{
    try input.ensure(4, 8)     // Explicit regular modular frame.
    try input.ensure(5, 0)     // Default flags, non-YCbCr, no upsampling.
    if alpha
    {
        try input.ensure(2, 0)
    }

    let groupSide = 128_u32 << try input.read(2)
    try input.ensure(5, 0)     // One pass, full canvas, replace blending.
    if alpha
    {
        try input.ensure(2, 0)
    }

    try input.ensure(1, 1)      // Last frame.
    try input.ensure(11, 0)     // Empty name, no filter, extensions, or TOC permutation.
    try input.align()
    return groupSide
}

internal func groupLanes(pixels, groups: u64)->u32
{
    let allocator = Swag.getContext().allocator
    let standard: typeinfo = Swag.Allocator
    if pixels < 256 * 256 or not allocator or Swag.kindOf(allocator) != standard
    {
        return 1
    }

    return Math.max(1_u32, Math.min(Swag.workerCount(), 4_u32, cast(u32, groups)))
}

struct GroupReadWork
{
    image:      *Image
    plan:       *const ResidualPlan
    transforms: GroupTransforms
    palette:    [..] const s32
    groups:     [..] const ([..] const u8)
    layout:     SampleLayout
    width, height, groupSide, columns, firstStream: u32
}

func readGroupLane(work: *const GroupReadWork, lane, lanes: u32) fail
{
    var index = lane
    while index < work.groups.count
    {
        let x                = (index % work.columns) * work.groupSide
        let y                = (index / work.columns) * work.groupSide
        var group            = BitInput{source: work.groups[index]}
        let sharedTransforms = ref work.transforms
        let channels         = sharedTransforms.palette.kind == .Palette ? work.layout.channels + 1 - sharedTransforms.palette.count : work.layout.channels
        let local            = try readGroupHeader(ref group, channels)
        let transforms       = try combineTransforms(sharedTransforms, ref local)
        let w                = Math.min(work.width - x, work.groupSide)
        let h                = Math.min(work.height - y, work.groupSide)
        var localPlan: ResidualPlan
        let plan             = try selectGroupTree(ref group, work.plan, ref localPlan, local.sharedTree, w * h >= 16_384)
        try readGroup(ref group, plan, work.image, ref transforms, x, y, w, h, work.layout, work.firstStream + index, work.palette)
        index += lanes
    }
}

func readGroups(work: *const GroupReadWork) fail
{
    // Each lane owns its entropy window and component planes. Groups write to disjoint rectangles.
    let samples   = cast(u64, work.groupSide) * work.groupSide * work.layout.channels
    let laneBytes = (samples + Math.min(samples, cast(u64, LzWindow))) * 4
    let limit     = cast(u32, Math.max(1_u64, (64_u64 * 1024 * 1024) / laneBytes))
    let lanes     = Math.min(limit, groupLanes(cast(u64, work.width) * work.height, work.groups.count))
    var jobs: Swag.TaskGroup
    for lane in 1 until lanes
    {
        jobs.spawn(func|work, lane, lanes|() fail
        {
            try readGroupLane(work, lane, lanes)
        })
    }

    try readGroupLane(work, 0, lanes)
    try jobs.join()
}

func decodeImage(bytes, exif: [..] const u8, options: DecodeOptions)->Image fail
{
    var input = BitInput{source: bytes}
    let shape = try readImageHeader(ref input)
    if not shape.width or not shape.height
    {
        fail InvalidFormatError{"JPEG XL image dimensions must be positive"}
    }

    let width       = shape.width
    let height      = shape.height
    let layout      = shape.samples
    let channels    = layout.channels
    let transposed  = shape.orientation >= 5
    let strideLimit = cast(u32, Swag.S32.Max) / (shape.format.bitsPerPixel() / 8)
    if width > strideLimit or height > Swag.S32.Max or (transposed and height > strideLimit)
    {
        fail UnsupportedFormatError{"JPEG XL dimensions exceed image limits"}
    }

    try options.checkImage(cast(s32, width), cast(s32, height), shape.format)
    var profile: Array!{u8}
    if shape.hasIcc
    {
        profile = try readIcc(ref input, options.decodeMetadata)
    }

    try input.align()
    let groupSide = try readFrameHeader(ref input, layout.alphaDepth != 0)

    let columns      = (width + groupSide - 1) / groupSide
    let rows         = (height + groupSide - 1) / groupSide
    let groupCount   = cast(u64, columns) * rows
    let dcSide       = groupSide * 8
    let dcCount      = cast(u64, (width + dcSide - 1) / dcSide) * ((height + dcSide - 1) / dcSide)
    let sectionCount = groupCount == 1 ? groupCount : groupCount + dcCount + 2
    if sectionCount > 65536
    {
        fail UnsupportedFormatError{"JPEG XL frame exceeds the group count limit"}
    }

    var sectionSize: Array!{u32}
    sectionSize.reserve(sectionCount)
    for sectionCount
    {
        sectionSize.add(try input.tier(LengthTiers))
    }

    try input.align()
    var start = input.offset >> 3
    var payload: u64
    for size in sectionSize
    {
        payload += size
    }

    if payload != bytes.count - start
    {
        fail InvalidFormatError{"JPEG XL table of contents does not match the codestream size"}
    }

    let w = cast(s32, width)
    let h = cast(s32, height)
    if w <= 0 or h <= 0
    {
        fail InvalidFormatError{"JPEG XL dimensions exceed image limits"}
    }

    var image: Image
    if options.decodePixels
    {
        image = Image.create(w, h, shape.format, alphaMode: shape.mode)
    }
    else if transposed
    {
        image = Image.describe(h, w, shape.format, shape.mode)
    }
    else
    {
        image = Image.describe(w, h, shape.format, shape.mode)
    }

    if profile.count
    {
        var entry: ImageMetadata
        entry.tag   = "ICC"
        entry.value = #move profile
        image.metadata.add(#move entry)
    }

    if options.decodeMetadata and exif.count
    {
        var entry: ImageMetadata
        entry.tag       = "Exif"
        entry.signature = 1
        entry.value.add(exif)
        image.metadata.add(#move entry)

        // The codestream orientation defines the upright raster.
        Exif.resetOrientation(ref image.metadata)
    }

    if options.decodeMetadata and shape.gamma
    {
        // Preserve the source transfer with the same integer units as the PNG gAMA field.
        let gamma = Math.nativeToBigEndian((shape.gamma + 50) / 100)
        var entry: ImageMetadata
        entry.tag = "gAMA"
        entry.value.add(Swag.makeSlice(cast([*] const u8, ref gamma), 4))
        image.metadata.add(#move entry)
    }

    if not options.decodePixels
    {
        return #move image
    }

    var globalGroup = BitInput{source: bytes[start until start + sectionSize[0]]}
    let large       = cast(u64, width) * height >= 16_384
    let globalPlan  = try readGlobalTree(ref globalGroup, large)
    let transforms  = try readGroupHeader(ref globalGroup, channels, groupCount == 1 ? width : 0_u32, height)
    var localPlan: ResidualPlan
    let plan        = try selectGroupTree(ref globalGroup, ref globalPlan, ref localPlan, transforms.sharedTree, large)

    if groupCount == 1
    {
        if transforms.squeezes.count
        {
            try readSqueezed(ref globalGroup, plan, ref image, ref transforms, width, height, layout)
        }
        else
        {
            try readGroup(ref globalGroup, plan, ref image, ref transforms, 0, 0, width, height, layout, 0)
        }

        image.orient(shape.orientation, keepWorkingBuffer: false)
        return #move image
    }

    var palette: Array!{s32}
    if transforms.palette.kind == .Palette
    {
        if transforms.palette.predictor
        {
            fail UnsupportedFormatError{"JPEG XL uses a predictive palette across multiple groups"}
        }

        palette = try readGlobalPalette(ref globalGroup, plan, ref transforms)
    }
    else if not plan.coding.prefix and globalGroup.remaining() > 7
    {
        let state = try beginEntropy(ref globalGroup, ref plan.coding)
        try finishEntropy(state, ref plan.coding)
    }

    try globalGroup.align()
    if globalGroup.offset >> 3 != globalGroup.source.count
    {
        fail UnsupportedFormatError{"JPEG XL global modular image uses additional data"}
    }

    start += sectionSize[0]
    for section in 1_u64 until dcCount + 2
    {
        if sectionSize[section]
        {
            fail UnsupportedFormatError{"JPEG XL modular frame uses additional DC or AC global data"}
        }
    }

    let firstSection = cast(u32, dcCount + 2)
    var groups: Array!{[..] const u8}
    groups.reserve(groupCount)
    for size in sectionSize.toSlice()[firstSection to]
    {
        groups.add(bytes[start until start + size])
        start += size
    }

    // Prediction trees address modular streams independently of the TOC order.
    // DC streams use three IDs per DC group and dequantization uses seventeen IDs.
    let firstStream = cast(u32, 1 + 3 * dcCount + 17)
    let work        = GroupReadWork{ref image, ref globalPlan, transforms, palette.toSlice(), groups.toSlice(), layout, width, height,
                                    groupSide, columns, firstStream}
    try readGroups(ref work)
    image.orient(shape.orientation, keepWorkingBuffer: false)

    return #move image
}

internal struct Decoder {}

internal impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => Format

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
    {
        if options.maxInputBytes and buffer.count > options.maxInputBytes
        {
            fail UnsupportedFormatError{"JPEG XL exceeds the encoded byte limit"}
        }

        var joined: Array!{u8}
        let data = try openContainer(buffer, ref joined)
        return try decodeImage(data.bytes, data.exif, options)
    }
}
