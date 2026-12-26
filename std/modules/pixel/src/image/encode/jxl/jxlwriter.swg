//! Format: JPEG XL modular images (ISO/IEC 18181-1).
//! Supported: 8- and 16-bit grayscale and RGB, with optional alpha.
//! Role: Writes a lossless modular frame, its table of contents, and entropy-coded groups.

#global #[Swag.StrictSafety]
#global namespace Jxl
#global private

using Swag, Core, Core.Errors

internal const GroupSide = 256_u32
const DcGroupSide        = 2048_u32

internal struct Tier
{
    width, offset: u32
}

internal const SizeTiers:   [4] Tier = [{9, 0}, {13, 0}, {18, 0}, {30, 0}]
internal const LengthTiers: [4] Tier = [{10, 0}, {14, 1024}, {22, 17408}, {30, 4211712}]

internal struct BitOutput
{
    bytes:   Array!{u8}
    word:    u64
    pending: u32
}

impl BitOutput
{
    #[Swag.Inline]
    internal mtd put(width: u32, value: u64)
        where ends .bytes
    {
        .word    |= value << .pending
        .pending += width
        if .pending >= 32
        {
            Math.writeLittleEndian(.bytes.emplaceSlice(4), 0, cast(u32, .word & 0xFFFFFFFF))
            .word    >>= 32
            .pending -= 32
        }
    }

    mtd align()
    {
        let count       = (.pending + 7) >> 3
        let destination = .bytes.emplaceSlice(count)
        var word        = .word
        for i in count
        {
            destination[i] = cast(u8, word & 255)
            word >>= 8
        }

        .word    = 0
        .pending = 0
    }

    internal mtd tier(value: u32, tiers: [..] const Tier) fail
        where ends .bytes
    {
        for ref option, selector in tiers where value >= option.offset and value - option.offset < 1_u32 << option.width
        {
            .put(2, selector)
            .put(option.width, value - option.offset)
            return
        }

        fail UnsupportedFormatError{"JPEG XL header value exceeds its field"}
    }

    internal mtd variable(value: u32)
        where ends .bytes
    {
        if not value
        {
            .put(1, 0)
            return
        }

        let bits = 31 - Math.leadingZeros(value)
        .put(1, 1)
        .put(4, bits)
        .put(bits, value - (1_u32 << bits))
    }
}

func writeDepth(output: *BitOutput, wide: bool)
{
    output.put(3, wide ? 6_u32 : 0_u32)
    if wide
    {
        output.put(6, 15)     // Sixteen-bit integer samples.
    }
}

// What every frame of a codestream shares.
internal struct CodestreamSettings
{
    width, height, channels:    u32
    gamma, loops:               u32
    orientation:                u32 = 1
    wide, associated, animated: bool
}

internal func writeImageHeader(output: *BitOutput, settings: *const CodestreamSettings, profile: [..] const u8) fail
    where ends output.bytes
    where ends output.bytes
{
    let gamma  = settings.gamma
    let wide   = settings.wide
    let hasIcc = profile.count != 0
    let rgb    = settings.channels >= 3
    let alpha  = settings.channels == 2 or settings.channels == 4
    output.put(16, 0x0AFF)
    output.put(1, 0)     // Full-range dimensions.
    try output.tier(settings.height - 1, SizeTiers)
    output.put(3, 0)     // Explicit aspect ratio.
    try output.tier(settings.width - 1, SizeTiers)

    output.put(1, 0)     // Explicit image metadata.
    let extended = settings.orientation != 1 or settings.animated
    output.put(1, cast(u32, extended))
    if extended
    {
        output.put(3, settings.orientation - 1)
        output.put(2, 0)     // No intrinsic size or preview.
        output.put(1, cast(u32, settings.animated))
        if settings.animated
        {
            output.put(2, 1)     // A thousand ticks
            output.put(2, 0)     // each second.
            output.put(2, settings.loops ? 3_u32 : 0_u32)
            if settings.loops
            {
                output.put(32, settings.loops)
            }

            output.put(1, 0)     // No time codes.
        }
    }

    writeDepth(output, wide)
    output.put(1, cast(u32, not wide))
    output.put(2, cast(u32, alpha))
    if alpha
    {
        let defaults = not (wide or settings.associated)
        output.put(1, cast(u32, defaults))
        if not defaults
        {
            output.put(2, 0)     // Single alpha plane.
            writeDepth(output, wide)
            output.put(2, 0)     // Full-resolution alpha.
            output.put(2, 0)     // Empty name.
            output.put(1, cast(u32, settings.associated))
        }
    }

    output.put(1, 0)     // Samples use their declared RGB color space.
    let defaultColor = rgb and not gamma and not hasIcc
    output.put(1, cast(u32, defaultColor))
    if not defaultColor
    {
        output.put(1, cast(u32, hasIcc))
        output.put(2, cast(u32, not rgb))
        if not hasIcc
        {
            output.put(2, 1)     // D65.
            if rgb
            {
                output.put(2, 1)     // sRGB primaries.
            }

            output.put(1, cast(u32, gamma != 0))
            if gamma
            {
                output.put(24, gamma)
            }
            else
            {
                output.put(2, 2)
                output.put(4, 11)     // sRGB transfer.
            }

            output.put(2, 1)     // Relative rendering intent.
        }
    }

    if extended
    {
        output.put(1, 1)     // Default SDR tone mapping.
    }

    output.put(2, 0)
    output.put(1, 1)     // Default transform data.
    if hasIcc
    {
        try writeIcc(output, profile)
    }

    output.align()
}

// The place of a frame in an animation. A still image is one last frame that covers the canvas.
internal struct FrameSettings
{
    animated:   bool
    last:       bool = true
    durationMs: u32
    area:       AnimationArea
    isCropped, isReference: bool
}

// The slot that keeps the canvas for the frames that replace a part of it. Slot 0 keeps nothing
// from a frame that has a duration.
const CanvasSlot = 1_u32

func writeBlend(output: *BitOutput, frame: *const FrameSettings)
{
    output.put(2, 0)     // Replace blending.
    if frame.isCropped
    {
        output.put(2, CanvasSlot)
    }
}

internal func writeFrameHeader(output: *BitOutput, frame: *const FrameSettings, alpha: bool) fail
    where ends output.bytes
{
    output.put(1, 0)     // Explicit frame parameters.
    output.put(2, 0)     // Regular frame.
    output.put(1, 1)     // Modular encoding.
    output.put(2, 0)     // Default flags.
    output.put(1, 0)     // RGB channel values.
    output.put(2, 0)     // No color upsampling.
    if alpha
    {
        output.put(2, 0)
    }

    output.put(2, 1)     // 256-square groups.
    output.put(2, 0)     // Single pass.
    output.put(1, cast(u32, frame.isCropped))
    if frame.isCropped
    {
        // The origin is signed, with the sign in the lowest bit.
        const CropTiers: [4] Tier = [{8, 0}, {11, 256}, {14, 2304}, {30, 18688}]
        try output.tier(2 * frame.area.x, CropTiers)
        try output.tier(2 * frame.area.y, CropTiers)
        try output.tier(frame.area.width, CropTiers)
        try output.tier(frame.area.height, CropTiers)
    }

    writeBlend(output, frame)
    if alpha
    {
        writeBlend(output, frame)
    }

    if frame.animated
    {
        output.put(2, 3)
        output.put(32, frame.durationMs)
    }

    output.put(1, cast(u32, frame.last))
    if not frame.last
    {
        output.put(2, frame.isReference ? CanvasSlot : 0_u32)
        if frame.isReference and not frame.isCropped
        {
            output.put(1, 0)     // Kept after the color transform.
        }
    }

    output.put(2, 0)     // Empty frame name.
    output.put(1, 0)     // Explicit loop filter options.
    output.put(1, 0)     // Gaborish disabled.
    output.put(2, 0)     // No edge-preserving filter iterations.
    output.put(2, 0)     // Loop filter extensions.
    output.put(2, 0)     // Frame extensions.
    output.put(1, 0)     // Canonical table-of-contents order.
    output.align()
}

func writeTreeInteger(output: *BitOutput, value: u32)
{
    let token = residualToken(value)
    output.put(2, cast(u32, Math.reverse(cast(u16, token))) >> 14)
    if token
    {
        let length = token - 1
        output.put(length, value - (1_u32 << length))
    }
}

func writeLengths(output: *BitOutput, model: *const EncodeModel)
{
    output.put(2, 0)     // Full code-length alphabet.
    // The sixteen code-length symbols have equal-length canonical codes.
    for symbol in LengthOrder
    {
        output.put(2, cast(u32, symbol < 16))
    }

    for at in model.alphabet
    {
        let length = model.lengths[at]
        output.put(4, cast(u32, Math.reverse(cast(u16, length))) >> 12)
    }
}

func writeTree(output: *BitOutput, models: *const EncodeModels)
{
    output.put(1, 1)       // Default DC quantization.
    output.put(1, 1)       // Shared meta-adaptive tree.
    output.put(1, 0)       // Tree tokens are independent.
    output.put(1, 1)       // A simple context map.
    output.put(2, 0)       // All tree contexts use one histogram.
    output.put(1, 1)       // Prefix-coded tree integers.
    output.put(4, 0)       // Hybrid unsigned integer configuration.
    output.variable(3)     // Four possible tokens.
    output.put(2, 1)       // Simple prefix code.
    if models.count == 1
    {
        output.put(2, 1)     // Two symbols, zero and three.
        output.put(2, 0)
        output.put(2, 3)
        output.put(1, 0)     // A leaf.
        output.put(1, 1)
        output.put(2, 1)     // Hybrid integer five selects the clamped gradient.
        output.put(3, 0)     // Zero offset and unit multiplier.
    }
    else
    {
        output.put(2, 3)
        for i in 4
        {
            output.put(2, i)
        }

        output.put(1, 0)     // Balanced code for tree integers.
        // Breadth-first channel splits at 1, 2, and 0, with right-side leaves first.
        for split in [2_u32, 4, 0]
        {
            writeTreeInteger(output, 1)
            writeTreeInteger(output, split)
        }

        for 4
        {
            for value in [0_u32, 5, 0, 0, 0]
            {
                writeTreeInteger(output, value)
            }
        }
    }

    output.put(1, cast(u32, models.runs))
    if models.runs
    {
        output.put(2, 3)     // LZ start symbol 8 + u(15).
        output.put(15, models.tables[0].runBase - 8)
        output.put(2, 0)     // Minimum run length three.
        output.put(4, 0)     // Hybrid length configuration.
    }

    if models.count > 1
    {
        let width = residualToken(models.count - 1 + cast(u32, models.runs))
        output.put(1, 1)
        output.put(2, width)
        for i in 4_u32
        {
            output.put(width, Math.min(3 - i, models.count - 1))
        }

        if models.runs
        {
            output.put(width, models.count)
        }
    }
    else if models.runs
    {
        output.put(1, 1)     // Literal table zero and distance table one.
        output.put(2, 1)
        output.put(2, 2)
    }

    output.put(1, 1)     // Prefix-coded residuals.
    for models.count + cast(u32, models.runs)
    {
        output.put(4, 0)     // Hybrid integer configuration.
    }

    for i in models.count
    {
        output.variable(models.tables[i].alphabet - 1)
    }

    if models.runs
    {
        output.variable(1)     // Distance alphabet contains zero and one.
    }

    for i in models.count
    {
        writeLengths(output, ref models.tables[i])
    }

    if models.runs
    {
        // The only distance is the immediately preceding residual.
        output.put(2, 1)
        output.put(2, 0)
        output.put(1, 1)
    }
}

internal struct OutputRun
{
    literal: u64
    count:   u32
}

impl OutputRun
{
    internal mtd finish(output: *BitOutput, model: *const EncodeModel)
        where ends output.bytes
    {
        let width = cast(u32, .literal & 63)
        if .count >= 4
        {
            let payload     = .count - 4
            let token       = residualToken(payload)
            let symbol      = model.runBase + token
            let prefixWidth = cast(u32, model.lengths[symbol])
            let extra       = token ? token - 1 : 0_u32
            if (.count - 1) * width > prefixWidth + extra
            {
                let suffix = token ? payload - (1_u32 << extra) : 0_u32
                output.put(width, .literal >> 6)
                output.put(prefixWidth + extra, (suffix << prefixWidth) | model.prefixes[symbol])
                return
            }
        }

        for .count
        {
            output.put(width, .literal >> 6)
        }
    }

    #[Swag.Inline]
    mtd write!{Runs: bool}(output: *BitOutput, model: *const EncodeModel, literal: u64)
    {
        if Runs
        {
            if .literal == literal
            {
                .count += 1
            }
            else
            {
                if .count == 1
                {
                    output.put(cast(u32, .literal & 63), .literal >> 6)
                }
                else if .count
                {
                    .finish(output, model)
                }

                .literal = literal
                .count   = 1
            }
        }
        else
        {
            output.put(cast(u32, literal & 63), literal >> 6)
        }
    }
}

func writeGroupHeader(output: *BitOutput, transformColor: bool)
{
    output.put(2, 3)     // Shared tree and default weighted predictor settings.
    output.put(2, cast(u32, transformColor))
    if transformColor
    {
        output.put(2, 0)     // Reversible color transform.
        output.put(5, 0)     // Start with the first color channel.
        output.put(2, 0)     // YCoCg.
    }
}

// Writes the residuals of the samples of `row` that are `stride` elements apart, from the first one. `preceding`
// is the row above, of the same size.
internal func writeRow!{T, Sample, Runs: bool, Top: bool}(output: *BitOutput, model: *const EncodeModel, run: *OutputRun, row, preceding: [..] const T, stride: u32)
    where ends output.bytes
{
    let above    = preceding[until row.count]
    var diagonal = Top ? 0_s32 : cast(s32, above[0])
    var left     = cast(s32, row[0])
    run.write!{Runs}(output, model, writeWord!{Sample}(model, left - diagonal))
    var position = cast(u64, stride)
    #static if T == s32 and Sample == u8 and not Top
    {
        using Math.Simd
        while position + 4 <= row.count
        {
            let current    = Slice.loadAt!{S32x4}(row, position)
            let west       = Slice.loadAt!{S32x4}(row, position - 1)
            let north      = Slice.loadAt!{S32x4}(above, position)
            let northWest  = Slice.loadAt!{S32x4}(above, position - 1)
            let minimum    = Math.min(west, north)
            let maximum    = Math.max(west, north)
            let prediction = Math.clamp(west + north - northWest, minimum, maximum)
            var deltas: [4] s32
            Slice.storeAt(deltas, 0, current - prediction)
            for delta in deltas
            {
                run.write!{Runs}(output, model, writeWord!{Sample}(model, delta))
            }

            position += 4
        }

        left     = row[position - 1]
        diagonal = above[position - 1]
    }

    while position < row.count
    {
        let current = cast(s32, row[position])
        var delta   = current - left
        if not Top
        {
            let top = cast(s32, above[position])
            delta    = residual(current, left, top, diagonal)
            diagonal = top
        }

        run.write!{Runs}(output, model, writeWord!{Sample}(model, delta))
        left     = current
        position += stride
    }
}

func writeGroupSamples!{T, Runs: bool}(output: *BitOutput, models: *const EncodeModels, image: *const Image, left, top, width, height, channels: u32, swapped: bool)
    where ends output.bytes
{
    let color = channels >= 3
    var run:  OutputRun
    let first = cast(u64, left) * channels
    let span  = cast(u64, width) * channels
    var rows: [2] Array!{T}
    rows[0].resizeUninitialized(span)
    rows[1].resizeUninitialized(span)
    if color
    {
        let area = cast(u64, width) * height
        let red  = swapped ? 2_u32 : 0_u32
        let blue = 2 - red
        var samples: Array!{s32}
        samples.resizeUninitialized(3 * area)
        let planes = samples.toSlice()
        for y in height
        {
            copyRow!{T}(image, top + y, first, rows[0].toSlice())
            let row    = rows[0].toSlice()
            let start  = cast(u64, y) * width
            let luma   = planes[start to][until width]
            let orange = planes[area + start to][until width]
            let green  = planes[2 * area + start to][until width]
            for x in width
            {
                let values = colorComponents!{T}(row[cast(u64, x) * channels to], red, blue)
                luma[x]   = values[0]
                orange[x] = values[1]
                green[x]  = values[2]
            }
        }

        for channel in 3_u32
        {
            let plane = planes[channel * area to][until area]
            let model = ref models.tables[models.count == 1 ? 0 : channel]
            writeRow!{s32, T, Runs, true}(output, model, ref run, plane[until width], plane[until width], 1)
            for y in 1 until cast(u64, height)
            {
                writeRow!{s32, T, Runs, false}(output, model, ref run, plane[y * width to][until width], plane[(y - 1) * width to][until width], 1)
            }

            if Runs and models.count > 1
            {
                run.finish(output, model)
                run = {}
            }
        }
    }

    for channel in (color ? 3_u32 : 0_u32) until channels
    {
        let model = ref models.tables[models.count == 1 ? 0 : channel]
        for y in height
        {
            copyRow!{T}(image, top + y, first, rows[y & 1].toSlice())
            let row       = rows[y & 1].toSlice()[channel to]
            let preceding = rows[(y + 1) & 1].toSlice()[channel to]
            if y
            {
                writeRow!{T, T, Runs, false}(output, model, ref run, row, preceding, channels)
            }
            else
            {
                writeRow!{T, T, Runs, true}(output, model, ref run, row, row, channels)
            }
        }

        if Runs and models.count > 1
        {
            run.finish(output, model)
            run = {}
        }
    }

    if Runs and models.count == 1
    {
        run.finish(output, ref models.tables[0])
    }
}

func writeGroup!{T}(output: *BitOutput, models: *const EncodeModels, image: *const Image, left, top, width, height, channels: u32, swapped, globalGroup: bool)
{
    writeGroupHeader(output, globalGroup and channels >= 3)
    if models.runs
    {
        writeGroupSamples!{T, true}(output, models, image, left, top, width, height, channels, swapped)
    }
    else
    {
        writeGroupSamples!{T, false}(output, models, image, left, top, width, height, channels, swapped)
    }

    output.align()
}

struct GroupWriteWork
{
    #[Swag.View]
    image: *const Image

    #[Swag.View]
    models: *const EncodeModels

    width, height, columns, channels: u32
    swapped: bool
}

// Encodes the groups of the picture that start with the group `first`.
func writeGroupLane!{T}(work: *const GroupWriteWork, groups: [..] Array!{u8}, first: u32)
{
    for at in cast(u32, groups.count)
    {
        let index = first + at
        let x     = (index % work.columns) * GroupSide
        let y     = (index / work.columns) * GroupSide
        var group: BitOutput
        writeGroup!{T}(ref group, work.models, work.image, x, y, Math.min(work.width - x, GroupSide),
                       Math.min(work.height - y, GroupSide), work.channels, work.swapped, false)
        groups[at] = #move group.bytes
    }
}

func writeGroups!{T}(work: *const GroupWriteWork, groups: [..] Array!{u8})
{
    var lanes = Swag.lanesOf(groups, 1, groupLanes(cast(u64, work.width) * work.height, groups.count))
    let mine  = lanes.take()
    var jobs: Swag.TaskGroup
    for lane in 1 until lanes.count()
    {
        let part  = lanes.take()
        let first = cast(u32, lanes.firstRow(lane))
        jobs.spawn(func|work, part, first|()
        {
            writeGroupLane!{T}(work, part, first)
        })
    }

    writeGroupLane!{T}(work, mine, 0)
}

func writePayload!{T}(output: *ConcatBuffer, source: *const Image, palette: *const PaletteImage, channels: u32, swapped: bool, width, height, columns: u32, groupCount, dcCount: u64) fail
{
    let indexed        = palette.count != 0
    let sampleChannels = indexed ? 1_u32 : channels
    var header, globalGroup: BitOutput
    let models         = makeModels!{T}(source, sampleChannels)
    writeTree(ref globalGroup, ref models)
    if indexed
    {
        try writePalette!{T}(ref globalGroup, ref models.tables[0], palette, channels)
    }

    if groupCount == 1
    {
        if indexed
        {
            if models.runs
            {
                writeGroupSamples!{T, true}(ref globalGroup, ref models, source, 0, 0, width, height, 1, false)
            }
            else
            {
                writeGroupSamples!{T, false}(ref globalGroup, ref models, source, 0, 0, width, height, 1, false)
            }

            globalGroup.align()
        }
        else
        {
            writeGroup!{T}(ref globalGroup, ref models, source, 0, 0, width, height, channels, swapped, true)
        }

        try header.tier(cast(u32, globalGroup.bytes.count), LengthTiers)
        header.align()
        output.addBytes(header.bytes.toSlice())
        output.addBytes(globalGroup.bytes.toSlice())
        return
    }

    if not indexed
    {
        writeGroupHeader(ref globalGroup, channels >= 3)
    }

    globalGroup.align()
    try header.tier(cast(u32, globalGroup.bytes.count), LengthTiers)
    for dcCount + 1
    {
        try header.tier(0, LengthTiers)
    }

    var groups: Array!{Array!{u8}}
    groups.resize(groupCount)
    let work = GroupWriteWork{source, ref models, width, height, columns, sampleChannels, swapped}
    writeGroups!{T}(ref work, groups.toSlice())
    for ref group in groups
    {
        try header.tier(cast(u32, group.count), LengthTiers)
    }

    header.align()
    output.addBytes(header.bytes.toSlice())
    output.addBytes(globalGroup.bytes.toSlice())
    for ref group in groups
    {
        output.addBytes(group.toSlice())
        group.free()
    }
}

// Writes the table of contents and the groups that follow a frame header.
func writeSections!{T}(output: *ConcatBuffer, image: *const Image, channels: u32) fail
{
    let width   = cast(u32, image.width)
    let height  = cast(u32, image.height)
    let swapped = image.pixelFormat == .BGR8 or image.pixelFormat == .BGRA8
    var palette: PaletteImage
    #static if T == u8
    {
        palette = makePalette(image, width, height, channels, swapped)
    }

    let indexed    = palette.count != 0
    let columns    = (width + GroupSide - 1) / GroupSide
    let rows       = (height + GroupSide - 1) / GroupSide
    let groupCount = cast(u64, columns) * rows
    let dcCount    = cast(u64, (width + DcGroupSide - 1) / DcGroupSide) * ((height + DcGroupSide - 1) / DcGroupSide)
    if indexed and palette.count > 256
    {
        try writePayload!{u16}(output, ref palette.indices, ref palette, channels, false,
                               width, height, columns, groupCount, dcCount)
    }
    else
    {
        let source = indexed ? ref palette.indices : image
        try writePayload!{T}(output, source, ref palette, channels, swapped,
                             width, height, columns, groupCount, dcCount)
    }
}

internal func checkFrameSize(width, height: u32) fail
{
    let groups    = cast(u64, (width + GroupSide - 1) / GroupSide) * ((height + GroupSide - 1) / GroupSide)
    let lowGroups = cast(u64, (width + DcGroupSide - 1) / DcGroupSide) * ((height + DcGroupSide - 1) / DcGroupSide)
    if groups + lowGroups + 2 > 65536
    {
        fail UnsupportedFormatError{"JPEG XL frame exceeds the group count limit"}
    }
}

internal func sampleBytes(format: PixelFormat)->u32 fail
{
    switch format
    {
    case .Gray8, .GrayAlpha8, .RGB8, .BGR8, .RGBA8, .BGRA8: return 1
    case .Gray16, .GrayAlpha16, .RGB16, .RGBA16: return 2
    default: fail UnsupportedFormatError{"JPEG XL output requires unsigned 8- or 16-bit grayscale or RGB"}
    }
}

internal func writeFrameData(output: *ConcatBuffer, image: *const Image) fail
    where ends output.firstBucket
{
    let bytes    = try sampleBytes(image.pixelFormat)
    let channels = cast(u32, image.pixelFormat.bitsPerPixel()) / (8 * bytes)
    if bytes == 1
    {
        try writeSections!{u8}(output, image, channels)
    }
    else
    {
        try writeSections!{u16}(output, image, channels)
    }
}

func writeCodestream(output: *ConcatBuffer, image: *const Image, gamma, orientation: u32, profile: [..] const u8) fail
{
    let bytes    = try sampleBytes(image.pixelFormat)
    let settings = CodestreamSettings{
        width: cast(u32, image.width),
        height: cast(u32, image.height),
        channels: cast(u32, image.pixelFormat.bitsPerPixel()) / (8 * bytes),
        gamma: gamma,
        orientation: orientation,
        wide: bytes == 2,
        associated: image.alphaMode == .Premultiplied}
    try checkFrameSize(settings.width, settings.height)

    var header: BitOutput
    try writeImageHeader(ref header, ref settings, profile)
    let frame: FrameSettings
    try writeFrameHeader(ref header, ref frame, settings.channels == 2 or settings.channels == 4)
    output.addBytes(header.bytes.toSlice())
    try writeFrameData(output, image)
}

// The metadata records that change what the encoder writes.
internal struct EncodeMetadata
{
    exif:    Array!{u8}
    profile: Array!{u8}
    gamma:   u32
}

internal func readEncodeMetadata(image: *const Image)->EncodeMetadata
{
    var result = EncodeMetadata{exif: Exif.blockWithDensity(image.metadata.toSlice())}
    result.profile = Metadata.profileOf(image.metadata.toSlice())
    for ref record in image.metadata
    {
        if record.isTag("gAMA") and record.value.count == 4
        {
            let value = boxWord(record.value.toSlice())
            if value <= 100_000
            {
                result.gamma = value * 100
            }
        }
    }

    return result
}

internal struct Encoder {}

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat => Format

    mtd impl encode(buffer: *ConcatBuffer, image: Image, options: maybe any) fail
        where ends buffer.firstBucket
    {
        if options != null
        {
            fail BadParameterError{"JPEG XL modular encoding does not take options"}
        }

        let records     = readEncodeMetadata(ref image)
        let orientation = Exif.orientationOf(image.metadata.toSlice())
        let xmp         = Metadata.xmpOf(image.metadata.toSlice())
        if not records.exif.count and not xmp.count
        {
            try writeCodestream(buffer, ref image, records.gamma, orientation, records.profile.toSlice())
            return
        }

        var codestream: ConcatBuffer
        try writeCodestream(ref codestream, ref image, records.gamma, orientation, records.profile.toSlice())
        writeContainer(buffer, records.exif.toSlice(), xmp, ref codestream)
    }
}
