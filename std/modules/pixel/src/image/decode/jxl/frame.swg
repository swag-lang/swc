//! Format: JPEG XL frames.
//! Role: Reads the sections of one frame and runs its reconstruction stages.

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

internal struct FrameEntry
{
    header:   FrameHeader
    sections: Array!{[..] const u8}     // In logical order. A small frame has a single section.
}

internal struct FrameWork
{
    image:       *const ImageHeader
    playback:    *Playback
    entry:       *const FrameEntry
    header:      *const FrameHeader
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
    jpeg:        maybe *JpegCoefficients     // Receives the stored coefficients in place of the picture.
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
    result.sections.reserve(count)
    for count
    {
        result.sections.add("")
    }

    for size, index in sizes
    {
        if size > input.source.count - start
        {
            fail InvalidFormatError{"JPEG XL frame section exceeds the codestream"}
        }

        result.sections[order.count ? order[index] : index] = input.source[start until start + size]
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
    mtd const isSingle()->bool => .entry.sections.count == 1

    mtd readGlobal(input: *BitInput) fail
    {
        let frame  = .header
        let extras = cast(u32, .image.extras.count)
        if frame.flags & FramePatches
        {
            // Patches may reach the end of the last blocks.
            let width  = frame.modular ? frame.codedWidth : frame.blockWidth * 8
            let height = frame.modular ? frame.codedHeight : frame.blockHeight * 8
            try .patches.read(input, extras, ref .playback.slots, width, height)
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
            .colorPlanes = not .image.color.rgb and frame.color == .Direct ? 1 : 3
        }

        let area = cast(u64, frame.codedWidth) * frame.codedHeight
        if try input.read(1)
        {
            let limit = 1024 + area * (.colorPlanes + extras) / 16
            .plan = try readPredictionPlan(input, Math.min(limit, 1_u64 << 22), area >= 16_384)
        }

        // Reversible transforms can add one bit to the samples.
        const NarrowDepth = 16_u32
        .modular.depth = .image.depth.bits
        .modular.wide  = .image.depth.bits > NarrowDepth
        for ref extra in .image.extras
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
            plane.samples.reserve(samples)
            plane.samples.resizeUninitialized(samples)
            if samples
            {
                Memory.clear(plane.samples.storage(), samples * #sizeof(s32))
            }
        }
    }

    // Reads the part of the global modular planes that falls into one group.
    mtd readModularGroup(input: *BitInput, area: GroupRect, low, high: s32, stream: u32) fail
    {
        func visit(plane: *const ModularPlane, area: GroupRect, low, high: s32)->GroupRect
        {
            let shift = Math.min(plane.horizontalShift, plane.verticalShift)
            if shift < low or shift > high or not plane.width or not plane.height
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

        var local  = ModularImage{depth: .modular.depth, wide: .modular.wide}
        let planes = .modular.planes.toSlice()[.pending to]
        for ref plane in planes
        {
            let rect = visit(plane, area, low, high)
            if rect.width and rect.height
            {
                local.addPlane(rect.width, rect.height, plane.horizontalShift, plane.verticalShift)
            }
        }

        if not local.planes.count
        {
            return
        }

        try local.read(input, ref .plan, stream)
        var next: u64
        for ref plane in planes
        {
            let rect = visit(plane, area, low, high)
            if not rect.width or not rect.height
            {
                continue
            }

            let source = local.planes[next].samples.storage()
            let target = plane.samples.storage() + cast(u64, rect.top) * plane.width + rect.left
            for y in rect.height
            {
                Memory.copy(target + cast(u64, y) * plane.width, source + cast(u64, y) * rect.width, cast(u64, rect.width) * #sizeof(s32))
            }

            next += 1
        }
    }

    mtd readLowGroup(input: *BitInput, index: u32) fail
    {
        let frame  = .header
        let side   = frame.groupSide
        let left   = index % frame.lowColumns * side
        let top    = index / frame.lowColumns * side
        let width  = Math.min(side, frame.blockWidth - left)
        let height = Math.min(side, frame.blockHeight - top)
        let count  = frame.lowCount()
        if not frame.modular and not (frame.flags & FrameSharedLow)
        {
            try .blocks.readLow(input, frame, ref .plan, 1 + index, left, top, width, height, .jpeg)
        }

        try .readModularGroup(input, {left * 8, top * 8, side * 8, side * 8}, 3, 1000, 1 + count + index)
        if not frame.modular
        {
            try .blocks.readLayout(input, frame, ref .plan, 1 + 2 * count + index, left, top, width, height)
        }
    }

    mtd readGroup(inputs: [..] *BitInput, index: u32, scratch: *BlockScratch) fail
    {
        let frame  = .header
        let side   = frame.groupSide
        let left   = index % frame.groupColumns * side
        let top    = index / frame.groupColumns * side
        let stream = 1 + 3 * frame.lowCount() + BlockMatrixCount + index
        if not frame.modular
        {
            let blocks = side / 8
            let x      = left / 8
            let y      = top / 8
            try readBlockGroup(ref .blocks,
                               frame,
                               inputs,
                               {x, y, Math.min(blocks, frame.blockWidth - x), Math.min(blocks, frame.blockHeight - y)},
                               .image.rounding,
                               ref .canvas.colors,
                               scratch,
                               .jpeg)
        }

        for pass in frame.passes.count
        {
            let bracket = frame.passes.bracket(pass)
            try .readModularGroup(inputs[pass], {left, top, side, side}, bracket.low, bracket.high, stream + pass * frame.groupCount())
        }
    }

    mtd prepareBlocks() fail
    {
        let frame = .header
        if frame.flags & FrameSharedLow
        {
            if frame.lowLevel >= 4
            {
                fail InvalidFormatError{"JPEG XL frame has no usable low-frequency frame"}
            }

            let saved = ref .playback.lows[frame.lowLevel]
            for c in 3
            {
                if saved.colors[c].width < frame.blockWidth or saved.colors[c].height < frame.blockHeight
                {
                    fail InvalidFormatError{"JPEG XL frame has no usable low-frequency frame"}
                }

                .blocks.low[c] = saved.colors[c].clone()
            }
        }
        else if not (frame.flags & FrameUnsmoothLow)
        {
            if not frame.usesFullChroma()
            {
                fail InvalidFormatError{"JPEG XL subsampled chroma cannot smooth its low frequencies"}
            }

            .blocks.smoothLow()
        }

        for c in 3_u32
        {
            let shift = frame.chroma[c]
            .canvas.colors[c] = makePlane(divideUp(frame.codedWidth, 1_u32 << shift[0]),
                                          divideUp(frame.codedHeight, 1_u32 << shift[1]),
                                          (frame.blockWidth * 8) >> shift[0],
                                          (frame.blockHeight * 8) >> shift[1])
        }
    }

    // Reads every section, leaving the raw planes ready for reconstruction.
    internal mtd read() fail
    {
        let frame    = .header
        let sections = ref .entry.sections
        var input    = BitInput{source: sections[0]}
        let matrices = 1 + 3 * frame.lowCount()
        try .readGlobal(ref input)
        if .isSingle()
        {
            try .readLowGroup(ref input, 0)
            if not frame.modular
            {
                try .prepareBlocks()
                try .blocks.readHighGlobal(ref input, frame, ref .plan, matrices, .jpeg)
            }

            var scratch: BlockScratch
            var inputs:  [1] *BitInput = [ref input]
            try .readGroup(inputs, 0, ref scratch)
        }
        else
        {
            let area = cast(u64, frame.codedWidth) * frame.codedHeight
            try runLanes(me, groupLanes(area, frame.lowCount()), ref readLowGroups)
            if not frame.modular
            {
                try .prepareBlocks()
                var high = BitInput{source: sections[1 + frame.lowCount()]}
                try .blocks.readHighGlobal(ref high, frame, ref .plan, matrices, .jpeg)
            }

            try runLanes(me, groupLanes(area, frame.groupCount()), ref readGroups)
        }

        try .modular.restore()
    }
}

func readLowGroups(work: *FrameWork, lane, lanes: u32) fail
{
    var index = lane
    while index < work.header.lowCount()
    {
        var input = BitInput{source: work.entry.sections[1 + index]}
        try work.readLowGroup(ref input, index)
        index += lanes
    }
}

func readGroups(work: *FrameWork, lane, lanes: u32) fail
{
    let frame = work.header
    let count = frame.groupCount()
    var scratch: BlockScratch
    var index = lane
    while index < count
    {
        var inputs:   [11] BitInput
        var pointers: Array!{*BitInput}
        for pass in frame.passes.count
        {
            inputs[pass].source = work.entry.sections[2 + frame.lowCount() + cast(u64, pass) * count + index]
            pointers.add(ref inputs[pass])
        }

        try work.readGroup(pointers.toSlice(), index, ref scratch)
        index += lanes
    }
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
        let line   = source.samples.storage() + cast(u64, y) * source.width
        let output = target.row(y)
        for x in source.width
        {
            output[x] = depth.exponent ? expandFloat(line[x], depth) : cast(f32, line[x]) * scale
        }
    }
}

struct FloatPlaneWork
{
    planes: *ModularImage
    colors: *ColorPlanes
    units:  [3] f32
}

func expandInternalColors(work: *FloatPlaneWork, lane, lanes: u32) fail
{
    // The modular planes store Y, X, and the difference between B and Y.
    let first  = ref work.planes.planes[0]
    let second = ref work.planes.planes[1]
    let third  = ref work.planes.planes[2]
    let start  = cast(u32, cast(u64, first.height) * lane / lanes)
    let end    = cast(u32, cast(u64, first.height) * (lane + 1) / lanes)
    for y in start until end
    {
        let offset = cast(u64, y) * first.width
        let luma   = first.samples.storage() + offset
        let red    = second.samples.storage() + offset
        let blue   = third.samples.storage() + offset
        let a      = (deref work.colors)[0].row(y)
        let b      = (deref work.colors)[1].row(y)
        let c      = (deref work.colors)[2].row(y)
        for x in first.width
        {
            a[x] = cast(f32, red[x]) * work.units[0]
            b[x] = cast(f32, luma[x]) * work.units[1]
            c[x] = cast(f32, blue[x] + #wrap luma[x]) * work.units[2]
        }
    }
}

impl FrameWork
{
    mtd expandModular() fail
    {
        let frame = .header
        if .colorPlanes
        {
            for c in 3
            {
                let plane = ref .modular.planes[Math.min(cast(u32, c), .colorPlanes - 1)]
                .canvas.colors[c] = makePlane(plane.width, plane.height)
                if frame.color != .Xyb
                {
                    expandSamples(plane, ref .canvas.colors[c], .image.depth)
                }
            }

            if frame.color == .Xyb
            {
                var work = FloatPlaneWork{ref .modular, ref .canvas.colors, .lowUnits}
                let area = cast(u64, frame.codedWidth) * frame.codedHeight
                try runLanes(ref work, groupLanes(area, frame.codedHeight), ref expandInternalColors)
            }
        }

        for ref extra, index in .image.extras
        {
            let plane  = ref .modular.planes[.colorPlanes + index]
            var target = makePlane(plane.width, plane.height)
            expandSamples(plane, ref target, extra.depth)
            .canvas.extras.add(#move target)
        }
    }

    // Tells whether the integer samples already are the final picture.
    internal mtd const isDirect()->bool
    {
        let frame = .header
        if not frame.modular or
           frame.color != .Direct or
           frame.flags & (FrameNoise | FramePatches | FrameSplines) or
           frame.upsampling != 1 or
           frame.filter.smooth or
           frame.filter.iterations or
           frame.needsBlending() or
           frame.canBeReferenced() or
           .image.color.needsConversion() or
           .image.depth.exponent or
           .image.depth.bits > 16
        {
            return false
        }

        for extra, index in .image.extras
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
    internal mtd reconstruct(coding: *const OutputCoding) fail
    {
        let frame = .header
        try .expandModular()
        let colors = ref .canvas.colors
        for ref plane, c in deref colors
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

            try filterFrame(colors, ref frame.filter, ref sigma)
        }

        var together = frame.upsampling != 1
        for factor in frame.extraUpsampling
        {
            together = together and factor == frame.upsampling
        }

        for ref plane, index in .canvas.extras
        {
            let factor = frame.extraUpsampling[index]
            if not together and factor != 1
            {
                deref plane = try upsample(plane, ref .image.kernels, factor, frame.width, frame.height)
            }
        }

        try .patches.draw(.image, ref .playback.slots, ref .canvas)
        try .splines.draw(colors, .blocks.baseRatios)
        if frame.upsampling != 1
        {
            for ref plane in deref colors
            {
                deref plane = try upsample(plane, ref .image.kernels, frame.upsampling, frame.width, frame.height)
            }

            if together
            {
                for ref plane in .canvas.extras
                {
                    deref plane = try upsample(plane, ref .image.kernels, frame.upsampling, frame.width, frame.height)
                }
            }
        }

        if frame.flags & FrameNoise
        {
            var work = NoiseWork{colors: colors, levels: .noise, ratios: .blocks.baseRatios, side: frame.groupSide,
                                 visible: .playback.visible, hidden: .playback.hidden}
            try addNoise(ref work)
        }

        .canvas.present = true
        .canvas.early   = true
        if frame.kind == .LowFrequency
        {
            .playback.lows[frame.lowLevel - 1] = #move .canvas
            return
        }

        if frame.canBeReferenced() and frame.savesEarly
        {
            .playback.slots[frame.slot] = .canvas.clone()
        }

        .canvas.early = false
        let saves  = frame.canBeReferenced() and not frame.savesEarly
        let blends = frame.needsBlending()
        try convertColors(ref .canvas, coding, frame.color, blends or saves)
        if blends
        {
            try blendFrame(.image, frame, ref .playback.slots, ref .canvas)
        }

        if saves
        {
            .playback.slots[frame.slot] = .canvas.clone()
        }

        if frame.isVisible()
        {
            try finishColors(ref .canvas, .image, coding, frame.color == .Xyb and not (blends or saves))
        }
    }
}
