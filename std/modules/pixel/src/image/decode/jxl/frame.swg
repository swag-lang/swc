//! Format: JPEG XL frames.
//! Role: Reads the sections of one frame and runs its reconstruction stages.

#global #[Swag.StrictSafety]
#global namespace Jxl
#global private
#global #[Swag.Safety(.NaN, false)]

using Core.Math.Simd
using Swag, Core, Core.Errors

// Pictures kept between the frames of one codestream.
internal struct Playback
{
    slots: [4] Canvas
    lows:  [4] Canvas     // Low-frequency frames by level.
    visible, hidden: u32
}

// Place of a section in a codestream.
internal struct SectionRange
{
    start, count: u64
}

impl SectionRange
{
    #[Swag.Inline]
    internal mtd const of(bytes: [..] const u8)->[..] const u8
        where result from bytes
    {
        return bytes[.start until .start + .count]
    }
}

internal struct FrameEntry
{
    header:   FrameHeader
    sections: Array!{SectionRange}     // In logical order. A small frame has a single section.
}

// What the sections of a frame give, and the picture that they become.
internal struct FrameWork
{
    plan:        ResidualPlan
    blocks:      VarBlocks
    modular:     ModularImage
    colorPlanes: u32     // Leading modular planes that hold color.
    pending:     u32     // First modular plane stored in the group sections.
    lowUnits:    [3] f32 = [1.0 / 4096.0, 1.0 / 512.0, 1.0 / 256.0]
    noise:       [8] f32
    patches:     PatchSet
    splines:     SplineSet
    canvas:      Canvas
}

internal func readFrameEntry(input: *BitInput, image: *const ImageHeader, preview: bool)->FrameEntry fail
    where result from nothing
{
    var result: FrameEntry
    result.header = try readFrameHeader(input, image, preview)
    let frame  = ref result.header
    let groups = cast(u64, frame.groupCount()) * frame.passes.count
    let single = groups == 1
    let count  = single ? 1_u64 : 2 + frame.lowCount() + groups
    if count > 1_u64 << 20
    {
        fail UnsupportedFormatError{"JPEG XL frame exceeds the section count limit"}
    }

    var order: Array!{u32}
    if try input.read(1)
    {
        order = try readStandalonePermutation(input, cast(u32, count))
    }

    try input.align()
    var sizes: Array!{u32}
    sizes.reserve(count)
    for count
    {
        sizes.add(try input.tier(LengthTiers))
    }

    try input.align()
    var start = input.offset >> 3
    result.sections.resize(count)
    for size, index in sizes
    {
        if size > input.source.count - start
        {
            fail InvalidFormatError{"JPEG XL frame section exceeds the codestream"}
        }

        result.sections[order.count ? order[index] : index] = {start, size}
        start += size
    }

    input.offset = start << 3
    return #move result
}

struct GroupRect
{
    left, top, width, height: u32
}

impl FrameWork
{
    mtd readGlobal(input: *BitInput, image: *const ImageHeader, frame: *const FrameHeader, playback: *const Playback) fail
        where ends .blocks
        where ends .modular
        where ends .patches
        where ends .plan
        where ends .splines
    {
        let extras = cast(u32, image.extras.count)
        if frame.flags & FramePatches
        {
            // Patches may reach the end of the last blocks.
            let width  = frame.modular ? frame.codedWidth : frame.blockWidth * 8
            let height = frame.modular ? frame.codedHeight : frame.blockHeight * 8
            try .patches.read(input, extras, ref playback.slots, width, height)
        }

        if frame.flags & FrameSplines
        {
            try .splines.read(input, cast(u64, frame.codedWidth) * frame.codedHeight)
        }

        if frame.flags & FrameNoise
        {
            for ref level in .noise
            {
                deref level = cast(f32, try input.read(10)) / 1024
            }
        }

        if not try input.read(1)
        {
            for ref unit in .lowUnits
            {
                deref unit = try input.readHalf() / 128
                if deref unit < 1e-8
                {
                    fail InvalidFormatError{"JPEG XL low-frequency unit is invalid"}
                }
            }
        }

        if not frame.modular
        {
            try .blocks.readGlobal(input)
            .blocks.allocate(frame, .lowUnits)
        }

        if frame.modular
        {
            .colorPlanes = not image.color.rgb and frame.color == .Direct ? 1 : 3
        }

        let area = cast(u64, frame.codedWidth) * frame.codedHeight
        if try input.read(1)
        {
            let limit = 1024 + area * (.colorPlanes + extras) / 16
            .plan = try readPredictionPlan(input, Math.min(limit, 1_u64 << 22), area >= 16_384)
        }

        // Reversible transforms can add one bit to the samples.
        const NarrowDepth = 16_u32
        .modular.depth = image.depth.bits
        .modular.wide  = image.depth.bits > NarrowDepth
        for ref extra in image.extras
        {
            .modular.wide = .modular.wide or extra.depth.bits > NarrowDepth
        }

        for c in .colorPlanes
        {
            let shift = frame.chroma[c]
            .modular.addPlane(divideUp(frame.codedWidth, 1_u32 << shift[0]),
                              divideUp(frame.codedHeight, 1_u32 << shift[1]),
                              cast(s32, shift[0]),
                              cast(s32, shift[1]))
        }

        for factor in frame.extraUpsampling
        {
            let shift = cast(s32, Math.trailingZeros(factor)) - cast(s32, Math.trailingZeros(frame.upsampling))
            .modular.addPlane(divideUp(frame.width, factor), divideUp(frame.height, factor), shift, shift)
        }

        if not .modular.planes.count
        {
            return
        }

        let sharesTree = try .modular.readLayout(input)
        .pending = try .modular.readPlanes(input, ref .plan, sharesTree, 0, frame.groupSide)
        for ref plane in .modular.planes.toSlice()[.pending to]
        {
            let samples = cast(u64, plane.width) * plane.height
            plane.samples.resize(samples)
        }
    }

    mtd prepareBlocks(frame: *const FrameHeader, playback: *const Playback) fail
        where ends .blocks.low
        where ends .canvas.colors
    {
        if frame.flags & FrameSharedLow
        {
            if frame.lowLevel >= 4
            {
                fail InvalidFormatError{"JPEG XL frame has no usable low-frequency frame"}
            }

            let saved = ref playback.lows[frame.lowLevel]
            var low: [3] FloatPlane
            for c in 3
            {
                if saved.colors[c].width < frame.blockWidth or saved.colors[c].height < frame.blockHeight
                {
                    fail InvalidFormatError{"JPEG XL frame has no usable low-frequency frame"}
                }

                low[c] = saved.colors[c].clone()
            }

            .blocks.low = #move low
        }
        else if not (frame.flags & FrameUnsmoothLow)
        {
            if not frame.usesFullChroma()
            {
                fail InvalidFormatError{"JPEG XL subsampled chroma cannot smooth its low frequencies"}
            }

            .blocks.smoothLow()
        }

        var colors: ColorPlanes
        for c in 3_u32
        {
            let shift = frame.chroma[c]
            colors[c] = makePlane(divideUp(frame.codedWidth, 1_u32 << shift[0]),
                                  divideUp(frame.codedHeight, 1_u32 << shift[1]),
                                  (frame.blockWidth * 8) >> shift[0],
                                  (frame.blockHeight * 8) >> shift[1])
        }

        .canvas.colors = #move colors
    }

    mtd storeLowGroup(frame: *const FrameHeader, group: *const LowGroup, jpeg: maybe *JpegCoefficients) fail
    {
        if group.averages.planes.count
        {
            .blocks.storeLow(frame, group, jpeg)
        }

        storeModularPart(.modular.planes.toSlice()[.pending to], ref group.modular, lowGroupRect(frame, group), LowShifts)
        if group.count
        {
            try .blocks.storeLayout(frame, group)
        }
    }

    mtd readLowGroups(source: *const GroupSource, jpeg: maybe *JpegCoefficients) fail
        where lends me
        where lends source
    {
        let frame = source.frame
        let count = frame.lowCount()
        var groups: Array!{LowGroup}
        groups.resize(count)
        let work: *const FrameWork = me
        let parts  = groups.toSlice()
        let isJpeg = jpeg != null
        try parallel for |work, source, parts, isJpeg| index in count
        {
            var input = BitInput{source: source.sections[1 + index].of(source.bytes)}
            try readLowGroup(work, source.frame, ref input, cast(u32, index), isJpeg, ref parts[index])
        }

        for ref group in groups
        {
            try .storeLowGroup(frame, group, jpeg)
        }
    }

    // Reads the groups that hold the pixels.
    mtd readGroups(source: *const GroupSource, jpeg: maybe *JpegCoefficients) fail
        where ends .canvas.colors
        where ends jpeg.values
        where lends me
        where lends source
    {
        let frame = source.frame
        let count = frame.groupCount()
        if frame.modular
        {
            // The parts stay in memory until the end of their span.
            const Span = 256_u32
            var first: u32
            while first < count
            {
                let size = Math.min(count - first, Span)
                var groups: Array!{LaneParts}
                groups.resize(size)
                let work: *const FrameWork = me
                let parts = groups.toSlice()
                try parallel for |work, source, parts, first| at in size
                {
                    let index = first + cast(u32, at)
                    var inputs: GroupInputs
                    openGroup(source, index, ref inputs)
                    try readModularPasses(work, source.frame, ref inputs, index, ref parts[at])
                }

                .storeParts(frame, parts)
                first += size
            }

            return
        }

        // More runs than lanes even out their work.
        let lanes = groupLanes(cast(u64, frame.codedWidth) * frame.codedHeight, count)
        var groups: Array!{LaneParts}
        groups.resize(lanes == 1 ? 1_u32 : Math.min(2 * lanes, count))
        if let jpeg = jpeg
        {
            var values = #move jpeg.values
            try readCoefficientGroups(me, source, jpeg.columns, ref jpeg.scales, ref values[0], ref values[1], ref values[2], groups.toSlice())
            jpeg.values = #move values
        }
        else
        {
            var colors = #move .canvas.colors
            try readColorGroups(me, source, ref colors[0], ref colors[1], ref colors[2], groups.toSlice())
            .canvas.colors = #move colors
        }

        .storeParts(frame, groups.toSlice())
    }

    // Stores the parts of the global modular planes that the groups read.
    mtd storeParts(frame: *const FrameHeader, lanes: [..] const LaneParts)
    {
        let planes = .modular.planes.toSlice()[.pending to]
        for ref lane in lanes
        {
            for ref part in lane.parts
            {
                storeModularPart(planes, ref part.image, groupRect(frame, part.group), frame.passes.bracket(part.pass))
            }
        }
    }

    // Reads every section, leaving the raw planes ready for reconstruction.
    //
    // The sections are in `bytes`. `jpeg` receives the stored coefficients in place of the picture.
    internal mtd read(image: *const ImageHeader, frame: *const FrameHeader, bytes: [..] const u8, sections: [..] const SectionRange, playback: *const Playback, jpeg: maybe *JpegCoefficients = null) fail
        where ends jpeg.values
        where ends me
        where lends bytes
        where lends frame
        where lends me
        where lends sections
    {
        var input    = BitInput{source: sections[0].of(bytes)}
        let matrices = 1 + 3 * frame.lowCount()
        try .readGlobal(ref input, image, frame, playback)
        if sections.count == 1
        {
            var low: LowGroup
            try readLowGroup(me, frame, ref input, 0, jpeg != null, ref low)
            try .storeLowGroup(frame, ref low, jpeg)
            if not frame.modular
            {
                try .prepareBlocks(frame, playback)
                try .blocks.readHighGlobal(ref input, frame, ref .plan, matrices, jpeg)
            }

            // The group follows in the same section.
            let inputs = [input]
            let source = GroupSource{frame, bytes, sections, inputs, image.rounding}
            try .readGroups(ref source, jpeg)
        }
        else
        {
            let source = GroupSource{frame, bytes, sections, [], image.rounding}
            try .readLowGroups(ref source, jpeg)
            if not frame.modular
            {
                try .prepareBlocks(frame, playback)
                var high = BitInput{source: sections[1 + frame.lowCount()].of(bytes)}
                try .blocks.readHighGlobal(ref high, frame, ref .plan, matrices, jpeg)
            }

            try .readGroups(ref source, jpeg)
        }

        try .modular.restore()
    }
}

// Inputs of the passes of one group.
alias GroupInputs = [11] BitInput

// Where the groups of a frame are.
struct GroupSource
{
    #[Swag.View]
    frame: *const FrameHeader

    #[Swag.View]
    bytes: [..] const u8 = []

    #[Swag.View]
    sections: [..] const SectionRange = []

    // Input of the only group. It is empty when each group has its sections.
    #[Swag.View]
    single:   [..] const BitInput = []
    rounding: [4] f32
}

// Part of the global modular planes that one group reads in a pass.
struct GroupPart
{
    group, pass: u32
    image:       ModularImage
}

// Parts that one lane read.
struct LaneParts
{
    parts: Array!{GroupPart}
}

// Inclusive range of the smallest shift of the planes that a section holds.
alias ShiftRange = {low, high: s32}

const LowShifts: ShiftRange = {3, 1000}

func lowGroupRect(frame: *const FrameHeader, group: *const LowGroup)->GroupRect =>
{group.left * 8, group.top * 8, frame.groupSide * 8, frame.groupSide * 8}

func groupRect(frame: *const FrameHeader, index: u32)->GroupRect
{
    let side = frame.groupSide
    return {index % frame.groupColumns * side, index / frame.groupColumns * side, side, side}
}

// Returns the part of a global modular plane that falls into one group. It is empty when another section holds the plane.
func modularRect(plane: *const ModularPlane, area: GroupRect, shifts: ShiftRange)->GroupRect
{
    let shift = Math.min(plane.horizontalShift, plane.verticalShift)
    if shift < shifts.low or shift > shifts.high or not plane.width or not plane.height
    {
        return {}
    }

    let left = area.left >> plane.horizontalShift
    let top  = area.top >> plane.verticalShift
    if left >= plane.width or top >= plane.height
    {
        return {}
    }

    return {left, top, Math.min(area.width >> plane.horizontalShift, plane.width - left),
            Math.min(area.height >> plane.verticalShift, plane.height - top)}
}

// Reads the part of the global modular planes that falls into one group.
func readModularPart(work: *const FrameWork, input: *BitInput, area: GroupRect, shifts: ShiftRange, stream: u32)->ModularImage fail
    where result from nothing
{
    var part = ModularImage{depth: work.modular.depth, wide: work.modular.wide}
    for ref plane in work.modular.planes.toSlice()[work.pending to]
    {
        let rect = modularRect(plane, area, shifts)
        if rect.width and rect.height
        {
            part.addPlane(rect.width, rect.height, plane.horizontalShift, plane.verticalShift)
        }
    }

    if part.planes.count
    {
        try part.read(input, ref work.plan, stream)
    }

    return #move part
}

func storeModularPart(planes: [..] ModularPlane, part: *const ModularImage, area: GroupRect, shifts: ShiftRange)
{
    if not part.planes.count
    {
        return
    }

    var next: u64
    for ref plane in planes
    {
        let rect = modularRect(plane, area, shifts)
        if not rect.width or not rect.height
        {
            continue
        }

        let source = part.planes[next].samples.toSlice()
        let target = plane.samples.toSlice()
        let width  = cast(u64, rect.width)
        for y in rect.height
        {
            let first = (cast(u64, rect.top) + y) * plane.width + rect.left
            Slice.copy(target[first until first + width], source[y * width until (y + 1) * width])
        }

        next += 1
    }
}

func readLowGroup(work: *const FrameWork, frame: *const FrameHeader, input: *BitInput, index: u32, isJpeg: bool, group: *LowGroup) fail
    where ends group
{
    let side  = frame.groupSide
    let count = frame.lowCount()
    group.left   = index % frame.lowColumns * side
    group.top    = index / frame.lowColumns * side
    group.width  = Math.min(side, frame.blockWidth - group.left)
    group.height = Math.min(side, frame.blockHeight - group.top)
    if not frame.modular and not (frame.flags & FrameSharedLow)
    {
        try readLow(group, input, frame, ref work.plan, 1 + index, isJpeg)
    }

    group.modular = #move try readModularPart(work, input, lowGroupRect(frame, group), LowShifts, 1 + count + index)
    if not frame.modular
    {
        try readLayout(group, input, ref work.plan, 1 + 2 * count + index)
    }
}

// Places the inputs of a group at the start of each of its passes.
func openGroup(source: *const GroupSource, index: u32, inputs: *GroupInputs)
    where inputs keeps source
{
    if source.single.count
    {
        (deref inputs)[0] = source.single[0]
        return
    }

    let frame = source.frame
    for pass in frame.passes.count
    {
        (deref inputs)[pass].source = source.sections[2 + frame.lowCount() + cast(u64, pass) * frame.groupCount() + index].of(source.bytes)
    }
}

func readModularPasses(work: *const FrameWork, frame: *const FrameHeader, inputs: *GroupInputs, group: u32, lane: *LaneParts) fail
    where ends lane.parts
{
    let stream = 1 + 3 * frame.lowCount() + BlockMatrixCount + group
    for pass in frame.passes.count
    {
        lane.parts.add(GroupPart{group, pass, try readModularPart(work, ref (deref inputs)[pass], groupRect(frame, group), frame.passes.bracket(pass), stream + pass * frame.groupCount())})
    }
}

// Reads the groups of a frame made of blocks. `first`, `second`, and `third` have a tile of each channel for each group.
func readBlockGroups!{T}(work: *const FrameWork, source: *const GroupSource, first, second, third: Swag.Tiles!{T}, lanes: [..] LaneParts, jpegScales: *const ([3] Array!{s32})) fail
    where lends first
    where lends lanes
    where lends jpegScales
    where lends second
    where lends source
    where lends third
    where lends work
{
    let ones   = first.runs(lanes.count)
    let twos   = second.runs(lanes.count)
    let threes = third.runs(lanes.count)
    try parallel for |work, source, const ones, const twos, const threes, lanes, jpegScales| lane in lanes.count
    {
        let frame = source.frame
        let one   = ones[lane]
        let two   = twos[lane]
        let three = threes[lane]
        var scratch: BlockScratch
        for i in one.count()
        {
            let index = cast(u32, one.first() + i)
            let rect  = groupRect(frame, index)
            let side  = frame.groupSide / 8
            let x     = rect.left / 8
            let y     = rect.top / 8
            let area  = GroupArea{x, y, Math.min(side, frame.blockWidth - x), Math.min(side, frame.blockHeight - y)}
            var inputs: GroupInputs
            openGroup(source, index, ref inputs)
            try readBlockGroup!{T}(ref work.blocks, frame, inputs[until frame.passes.count], area, source.rounding, [one[i], two[i], three[i]], ref scratch, jpegScales)
            try readModularPasses(work, frame, ref inputs, index, ref lanes[lane])
        }
    }
}

func readColorGroups(work: *const FrameWork, source: *const GroupSource, first, second, third: *FloatPlane, lanes: [..] LaneParts) fail
    where lends first
    where lends lanes
    where lends second
    where lends source
    where lends third
    where lends work
{
    func tiles(frame: *const FrameHeader, plane: *FloatPlane, channel: u32)->Swag.Tiles!{f32} =>
        Swag.tilesOf(plane.samples.toSlice(), plane.stride, frame.groupSide >> frame.chroma[channel][0], frame.groupSide >> frame.chroma[channel][1])

    let frame = source.frame
    var unused: [3] Array!{s32}
    try readBlockGroups!{f32}(work, source, tiles(frame, first, 0), tiles(frame, second, 1), tiles(frame, third, 2), lanes, ref unused)
}

func readCoefficientGroups(work: *const FrameWork, source: *const GroupSource, columns: [3] u32, scales: *const ([3] Array!{s32}), first, second, third: *Array!{s16}, lanes: [..] LaneParts) fail
    where lends first
    where lends lanes
    where lends scales
    where lends second
    where lends source
    where lends third
    where lends work
{
    // The blocks of a row of blocks follow each other.
    func tiles(frame: *const FrameHeader, columns: [3] u32, values: *Array!{s16}, channel: u32)->Swag.Tiles!{s16} =>
        Swag.tilesOf(values.toSlice(), cast(u64, columns[channel]) * 64, (frame.groupSide * 8) >> frame.chroma[channel][0], (frame.groupSide / 8) >> frame.chroma[channel][1])

    let frame = source.frame
    try readBlockGroups!{s16}(work, source, tiles(frame, columns, first, 0), tiles(frame, columns, second, 1), tiles(frame, columns, third, 2), lanes, scales)
}

// Converts the stored bits of a sample to its value.
func expandFloat(sample: s32, depth: SampleDepth)->f32
{
    let bits     = cast #bit(u32, sample)
    let fraction = depth.bits - depth.exponent - 1
    let sign     = ((bits >> (depth.bits - 1)) & 1) << 31
    var exponent = (bits >> fraction) & ((1_u32 << depth.exponent) - 1)
    var mantissa = (bits & ((1_u32 << fraction) - 1)) << (23 - fraction)
    if depth.exponent < 8
    {
        if not (exponent | mantissa)
        {
            return cast #bit(f32, sign)
        }

        // The 8-bit exponent also gives subnormal samples a leading one.
        if not exponent
        {
            let shift = Math.leadingZeros(mantissa) - 8
            mantissa = (mantissa << shift) & 0x7F_FFFF
            exponent = 1 - #wrap shift
        }

        exponent = exponent + #wrap 128 - #wrap (1_u32 << (depth.exponent - 1))
    }

    return cast #bit(f32, sign | (exponent << 23) | mantissa)
}

func expandSamples(source: *const ModularPlane, target: *FloatPlane, depth: SampleDepth)
{
    let scale = depth.exponent ? 1_f32 : 1 / cast(f32, (1_u64 << depth.bits) - 1)
    for y in source.height
    {
        let line   = source.samples.toSlice()[cast(u64, y) * source.width until (cast(u64, y) + 1) * source.width]
        let output = target.row(y)
        for x in source.width
        {
            output[x] = depth.exponent ? expandFloat(line[x], depth) : cast(f32, line[x]) * scale
        }
    }
}

struct InternalColors
{
    #[Swag.View]
    planes: [..] const ModularPlane = []
    units:  [3] f32
}

impl InternalColors
{
    internal mtd const runLane(colors: *const ColorRows)
    {
        // The modular planes store Y, X, and the difference between B and Y.
        for y in colors.start until colors.end
        {
            let first = cast(u64, y) * colors.width
            let luma  = .planes[0].samples.toSlice()[first until first + colors.width]
            let red   = .planes[1].samples.toSlice()[first until first + colors.width]
            let blue  = .planes[2].samples.toSlice()[first until first + colors.width]
            let a     = colors.row(0, y)
            let b     = colors.row(1, y)
            let c     = colors.row(2, y)
            for x in colors.width
            {
                a[x] = cast(f32, red[x]) * .units[0]
                b[x] = cast(f32, luma[x]) * .units[1]
                c[x] = cast(f32, blue[x] + #wrap luma[x]) * .units[2]
            }
        }
    }
}

impl FrameWork
{
    mtd expandModular(image: *const ImageHeader, frame: *const FrameHeader)
        where ends .canvas
        where lends me
    {
        if .colorPlanes
        {
            var colors: ColorPlanes
            for ref color, c in colors
            {
                let plane  = ref .modular.planes[Math.min(cast(u32, c), .colorPlanes - 1)]
                var target = makePlane(plane.width, plane.height)
                if frame.color != .Xyb
                {
                    expandSamples(plane, ref target, image.depth)
                }

                deref color = #move target
            }

            .canvas.colors = #move colors

            if frame.color == .Xyb
            {
                let work = InternalColors{.modular.planes.toSlice(), .lowUnits}
                let area = cast(u64, frame.codedWidth) * frame.codedHeight
                runColorLanes!{InternalColors}(ref work, ref .canvas.colors, groupLanes(area, frame.codedHeight))
            }
        }

        for ref extra, index in image.extras
        {
            let plane  = ref .modular.planes[.colorPlanes + index]
            var target = makePlane(plane.width, plane.height)
            expandSamples(plane, ref target, extra.depth)
            .canvas.extras.add(#move target)
        }
    }

    // Tells whether the integer samples already are the final picture.
    internal mtd const isDirect(image: *const ImageHeader, frame: *const FrameHeader)->bool
    {
        if not frame.modular or
           frame.color != .Direct or
           frame.flags & (FrameNoise | FramePatches | FrameSplines) or
           frame.upsampling != 1 or
           frame.filter.smooth or
           frame.filter.iterations or
           frame.needsBlending() or
           frame.canBeReferenced() or
           image.color.needsConversion() or
           image.depth.exponent or
           image.depth.bits > 16
        {
            return false
        }

        for extra, index in image.extras
        {
            if frame.extraUpsampling[index] != 1 or
               extra.kind == .Spot or
               extra.kind == .Black or
               extra.depth.exponent or
               extra.depth.bits > 16
            {
                return false
            }
        }

        return true
    }

    // Runs the reconstruction stages and stores the pictures that later frames need.
    internal mtd reconstruct(image: *const ImageHeader, frame: *const FrameHeader, coding: *const OutputCoding, playback: *Playback) fail
        where ends .canvas
        where ends playback
        where lends image
        where lends me
        where lends coding
    {
        .expandModular(image, frame)
        if not frame.usesFullChroma()
        {
            var colors = #move .canvas.colors
            for ref plane, c in colors
            {
                if frame.chroma[c][0]
                {
                    deref plane = doubleChroma(plane, frame.codedWidth, plane.height, true)
                }

                if frame.chroma[c][1]
                {
                    deref plane = doubleChroma(plane, plane.width, frame.codedHeight, false)
                }
            }

            .canvas.colors = #move colors
        }

        if frame.filter.smooth or frame.filter.iterations
        {
            var sigma: FloatPlane
            if frame.modular
            {
                sigma = makePlane(divideUp(frame.codedWidth, 8), divideUp(frame.codedHeight, 8))
                for ref value in sigma.samples
                {
                    deref value = InverseSigmaNumerator / frame.filter.modularSigma
                }
            }
            else
            {
                sigma = .blocks.filterStrengths(frame)
            }

            filterFrame(ref .canvas.colors, ref frame.filter, ref sigma)
        }

        var together = frame.upsampling != 1
        for factor in frame.extraUpsampling
        {
            together = together and factor == frame.upsampling
        }

        for index in .canvas.extras.count
        {
            let factor = frame.extraUpsampling[index]
            if not together and factor != 1
            {
                .canvas.extras[index] = upsample(ref .canvas.extras[index], ref image.kernels, factor, frame.width, frame.height)
            }
        }

        try .patches.draw(image, ref playback.slots, ref .canvas)
        try .splines.draw(ref .canvas.colors, .blocks.baseRatios)
        if frame.upsampling != 1
        {
            var colors = #move .canvas.colors
            for ref plane in colors
            {
                deref plane = upsample(plane, ref image.kernels, frame.upsampling, frame.width, frame.height)
            }

            .canvas.colors = #move colors

            if together
            {
                for index in .canvas.extras.count
                {
                    .canvas.extras[index] = upsample(ref .canvas.extras[index], ref image.kernels, frame.upsampling, frame.width, frame.height)
                }
            }
        }

        if frame.flags & FrameNoise
        {
            let settings = NoiseSettings{levels: .noise, ratios: .blocks.baseRatios, side: frame.groupSide,
                                         visible: playback.visible, hidden: playback.hidden}
            addNoise(ref settings, ref .canvas.colors)
        }

        .canvas.present = true
        .canvas.early   = true
        if frame.kind == .LowFrequency
        {
            playback.lows[frame.lowLevel - 1] = #move .canvas
            return
        }

        if frame.canBeReferenced() and frame.savesEarly
        {
            playback.slots[frame.slot] = .canvas.clone()
        }

        .canvas.early = false
        let saves  = frame.canBeReferenced() and not frame.savesEarly
        let blends = frame.needsBlending()
        convertColors(ref .canvas, coding, frame.color, blends or saves)
        if blends
        {
            try blendFrame(image, frame, ref playback.slots, ref .canvas)
        }

        if saves
        {
            playback.slots[frame.slot] = .canvas.clone()
        }

        if frame.isVisible()
        {
            finishColors(ref .canvas, image, coding, frame.color == .Xyb and not (blends or saves))
        }
    }
}
