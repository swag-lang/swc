//! Format: JPEG XL variable-size block frames.
//! Role: Reads low frequencies, block layouts, and coefficients, then reconstructs the color planes.

#global namespace Jxl
#global private

using Core.Math.Simd, Core.Math
using Swag, Core, Core.Errors

struct BlockContexts
{
    map:        Array!{u32}
    count:      u32
    thresholds: [3] Array!{s32}     // Low-frequency limits of X, Y, and B.
    strengths:  Array!{u32}
    lowCount = 1_u32
}

const DefaultBlockContexts: [3 * BlockOrderCount] u32 = [0, 1, 2, 2, 3, 3, 4, 5, 6, 6, 6, 6, 6,
                                                         7, 8, 9, 9, 10, 11, 12, 13, 14, 14, 14, 14, 14,
                                                         7, 8, 9, 9, 10, 11, 12, 13, 14, 14, 14, 14, 14]

const NonzeroBuckets  = 37_u32
const DensityContexts = 458_u32

impl BlockContexts
{
    mtd const total()->u32 => .count * (NonzeroBuckets + DensityContexts)
}

struct PassCode
{
    orders: PassOrders
    coding: EntropyCode
}

// Everything shared by the groups of one frame.
internal struct VarBlocks
{
    low:         [3] FloatPlane     // One average per block of X, Y, and B, or Cb, Y, and Cr.
    lowContext:  Array!{u8}
    shapes:      Array!{u8}     // Twice the shape, plus one for the first block it covers.
    strengths:   Array!{u16}
    sharpness:   Array!{u8}
    ratios:      [2] Array!{s8}     // Correlation of X and B to Y for each 64x64 tile.
    tileColumns: u32
    lowScales:   [3] f32
    globalScale: u32
    lowStrength: u32
    colorFactor = 84_f32
    baseRatios:  [2] f32 = [0, 1]
    lowRatios:   [2] f32
    contexts:    BlockContexts
    matrices:    BlockMatrices
    natural:     NaturalOrders
    passes:      Array!{PassCode}
    histograms:  u32
}

const UnsetShape = 0xFF_u8

impl VarBlocks
{
    mtd const ratioFor(channel: u32, value: s32)->f32 => .baseRatios[channel] + cast(f32, value) / .colorFactor

    internal mtd readGlobal(input: *BitInput) fail
        where ends .contexts.map
        where ends .contexts.strengths
    {
        const ScaleTiers:    [4] Tier = [{11, 1}, {11, 2049}, {12, 4097}, {16, 8193}]
        const StrengthTiers: [4] Tier = [{0, 16}, {5, 1}, {8, 1}, {16, 1}]
        const FactorTiers:   [4] Tier = [{0, 84}, {0, 256}, {8, 2}, {16, 258}]
        .globalScale = try input.tier(ScaleTiers)
        .lowStrength = try input.tier(StrengthTiers)
        try .readContexts(input)
        var low: [2] s32
        if not try input.read(1)
        {
            .colorFactor = cast(f32, try input.tier(FactorTiers))
            for ref ratio in .baseRatios
            {
                deref ratio = try input.readHalf()
                if Math.abs(deref ratio) > 4
                {
                    fail InvalidFormatError{"JPEG XL color correlation is outside its valid range"}
                }
            }

            for ref value in low
            {
                deref value = cast(s32, try input.read(8)) - 128
            }
        }

        .lowRatios = [.ratioFor(0, low[0]), .ratioFor(1, low[1])]
    }

    mtd readContexts(input: *BitInput) fail
    {
        let contexts = ref .contexts
        if try input.read(1)
        {
            for value in DefaultBlockContexts
            {
                contexts.map.add(value)
            }

            contexts.count = 15
            return
        }

        const LowTiers:      [4] Tier = [{4, 0}, {8, 16}, {16, 272}, {32, 65808}]
        const StrengthTiers: [4] Tier = [{2, 1}, {3, 5}, {5, 13}, {8, 45}]
        for ref limits in contexts.thresholds
        {
            let count = try input.read(4)
            contexts.lowCount *= count + 1
            for count
            {
                limits.add(unzigzag(try input.tier(LowTiers)))
            }
        }

        let count = try input.read(4)
        for count
        {
            contexts.strengths.add(try input.tier(StrengthTiers))
        }

        if contexts.lowCount * (count + 1) > 64
        {
            fail InvalidFormatError{"JPEG XL block context map is too large"}
        }

        contexts.map.resize(3 * BlockOrderCount * contexts.lowCount * (count + 1))
        contexts.count = try readContextMap(input, ref contexts.map)
        if contexts.count > 16
        {
            fail InvalidFormatError{"JPEG XL block context map has too many contexts"}
        }
    }

    internal mtd allocate(frame: *const FrameHeader, lowUnits: [3] f32)
        where ends .strengths
    {
        let area = cast(u64, frame.blockWidth) * frame.blockHeight
        for c in 3_u32
        {
            .lowScales[c] = lowUnits[c] * 65536 / cast(f32, .globalScale) / cast(f32, .lowStrength)
            if not (frame.flags & FrameSharedLow)
            {
                .low[c] = makePlane(frame.blockWidth >> frame.chroma[c][0], frame.blockHeight >> frame.chroma[c][1])
            }
        }

        .lowContext.resize(area)
        .shapes.resize(area)
        .shapes.fill(UnsetShape)
        .strengths.resize(area)
        .sharpness.resize(area)
        .tileColumns = divideUp(frame.blockWidth, 8)
        for ref ratio in .ratios
        {
            ratio.resize(cast(u64, .tileColumns) * divideUp(frame.blockHeight, 8))
        }
    }

    // Reads the block averages of one low-frequency group.
    internal mtd readLow(input: *BitInput, frame: *const FrameHeader, shared: *const ResidualPlan, stream, left, top, width, height: u32, jpeg: maybe *JpegCoefficients) fail
    {
        const PlaneOf: [3] u32 = [1, 0, 2]
        let fraction  = try input.read(2)
        let precision = 1 / cast(f32, 1_u32 << fraction)
        if jpeg and fraction
        {
            fail UnsupportedFormatError{"JPEG XL low frequencies are finer than those of a JPEG"}
        }

        var image: ModularImage
        for source in PlaneOf
        {
            image.addPlane(width >> frame.chroma[source][0], height >> frame.chroma[source][1])
        }

        try image.read(input, shared, stream)
        for c in 3_u32
        {
            let plane = ref image.planes[PlaneOf[c]]
            let x     = left >> frame.chroma[c][0]
            let y     = top >> frame.chroma[c][1]
            let scale = .lowScales[c] * precision
            for row in plane.height
            {
                let source = plane.samples.storage() + row * plane.width
                let target = .low[c].row(y + row) + x
                for i in plane.width
                {
                    target[i] = cast(f32, source[i]) * scale
                }

                if jpeg
                {
                    jpeg.storeLow(c, x, y + row, source[until plane.width])
                }
            }
        }

        if frame.usesFullChroma()
        {
            for row in height
            {
                let luma = .low[1].row(top + row) + left
                for c in 2_u32
                {
                    let target = .low[2 * c].row(top + row) + left
                    for i in width
                    {
                        target[i] += luma[i] * .lowRatios[c]
                    }
                }
            }
        }

        if .contexts.lowCount <= 1
        {
            return
        }

        const Significance: [3] u32 = [0, 2, 1]
        for row in height
        {
            let target = .lowContext.storage() + cast(u64, top + row) * frame.blockWidth + left
            for i in width
            {
                var context: u32
                for c in Significance
                {
                    let plane  = ref image.planes[PlaneOf[c]]
                    let sample = plane.samples[(row >> frame.chroma[c][1]) * plane.width + (i >> frame.chroma[c][0])]
                    context *= cast(u32, .contexts.thresholds[c].count) + 1
                    for limit in .contexts.thresholds[c] where sample > limit
                    {
                        context += 1
                    }
                }

                target[i] = cast(u8, context)
            }
        }
    }

    // Reads the shapes, strengths, and correlations of the blocks in one low-frequency group.
    internal mtd readLayout(input: *BitInput, frame: *const FrameHeader, shared: *const ResidualPlan, stream, left, top, width, height: u32) fail
    {
        let area  = width * height
        let count = 1 + try input.read(32 - Math.leadingZeros(area - 1))
        if count > area
        {
            fail InvalidFormatError{"JPEG XL group declares more blocks than it can hold"}
        }

        var image: ModularImage
        for 2
        {
            image.addPlane(divideUp(width, 8), divideUp(height, 8), 3, 3)
        }

        image.addPlane(count, 2)
        image.addPlane(width, height)
        try image.read(input, shared, stream)
        for c in 2_u32
        {
            let plane = ref image.planes[c]
            for y in plane.height
            {
                let target = .ratios[c].storage() + (top / 8 + y) * .tileColumns + left / 8
                for x in plane.width
                {
                    target[x] = cast(s8, Math.clamp(plane.samples[y * plane.width + x], -128_s32, 127_s32))
                }
            }
        }

        let kinds     = image.planes[2].samples.storage()
        let strengths = kinds + count
        let sharpness = image.planes[3].samples.storage()
        let stride    = frame.blockWidth
        let shapes    = .shapes.storage() + cast(u64, top) * stride + left
        var next: u32
        for y in height
        {
            for x in width
            {
                let sharp = sharpness[y * width + x]
                if sharp < 0 or sharp > 7
                {
                    fail InvalidFormatError{"JPEG XL edge filter sharpness is invalid"}
                }

                let place = cast(u64, top + y) * stride + left + x
                .sharpness[place] = cast(u8, sharp)
                if shapes[cast(u64, y) * stride + x] != UnsetShape
                {
                    continue
                }

                if next >= count or kinds[next] < 0 or kinds[next] >= cast(s32, BlockShapeCount)
                {
                    fail InvalidFormatError{"JPEG XL block shape is invalid"}
                }

                let kind    = cast(u32, kinds[next])
                let shape   = BlockShapes[kind]
                let columns = cast(u32, shape.columns)
                let rows    = cast(u32, shape.rows)
                if columns * rows > 1 and not frame.usesFullChroma()
                {
                    fail InvalidFormatError{"JPEG XL large block cannot use subsampled chroma"}
                }

                if (x & 31) + columns > 32 or
                   (y & 31) + rows > 32 or
                   x + columns > width or
                   y + rows > height
                {
                    fail InvalidFormatError{"JPEG XL block crosses its group boundary"}
                }

                for row in rows
                {
                    let line = shapes + cast(u64, y + row) * stride + x
                    for column in columns
                    {
                        if line[column] != UnsetShape
                        {
                            fail InvalidFormatError{"JPEG XL blocks overlap"}
                        }

                        line[column] = cast(u8, kind * 2 + cast(u32, not row and not column))
                    }
                }

                .strengths[place] = cast(u16, 1 + Math.clamp(strengths[next], 0_s32, 255_s32))
                next += 1
            }
        }
    }

    // Attenuates the steps between averages wherever they stay within their quantization error.
    internal mtd smoothLow()
    {
        const Side   = 0.20345139757231578_f32
        const Corner = 0.0334829185968739_f32
        const Center = 1 - 4 * (Side + Corner)
        let width  = .low[0].width
        let height = .low[0].height
        if width <= 2 or height <= 2
        {
            return
        }

        var smoothed: [3] FloatPlane
        for c in 3_u32
        {
            smoothed[c] = .low[c].clone()
        }

        for y in 1 until height - 1
        {
            for x in 1 until width - 1
            {
                var gap = 0.5_f32
                var means: [3] f32
                for c in 3_u32
                {
                    let top     = .low[c].row(y - 1) + x
                    let middle  = .low[c].row(y) + x
                    let bottom  = .low[c].row(y + 1) + x
                    let sides   = (middle - 1)[0] + middle[1] + top[0] + bottom[0]
                    let corners = (top - 1)[0] + top[1] + (bottom - 1)[0] + bottom[1]
                    means[c] = middle[0] * Center + sides * Side + corners * Corner
                    gap      = Math.max(gap, Math.abs((middle[0] - means[c]) / .lowScales[c]))
                }

                let factor = Math.max(3 - 4 * gap, 0_f32)
                for c in 3_u32
                {
                    let sample = .low[c].row(y)[x]
                    smoothed[c].row(y)[x] = sample + (means[c] - sample) * factor
                }
            }
        }

        .low = #move smoothed
    }

    // Checks that the frame quantizes its blocks like a JPEG.
    mtd const checkJpeg() fail
    {
        const JpegUnit      = 1.0_f32 / (8 * 255)
        const UnitTolerance = 1e-8_f32
        let steps = .matrices.steps.toSlice()
        if steps.count != 3 * 64 or
           Math.abs(.matrices.unit - JpegUnit) > UnitTolerance or
           .colorFactor != 84 or
           .baseRatios[0] or
           .baseRatios[1] or
           .lowRatios[0] or
           .lowRatios[1]
        {
            fail InvalidFormatError{"JPEG XL frame does not hold the coefficients of a JPEG"}
        }

        for step in steps where step > 0xFFFF
        {
            fail InvalidFormatError{"JPEG XL quantization step exceeds the range of a JPEG"}
        }
    }

    internal mtd readHighGlobal(input: *BitInput, frame: *const FrameHeader, shared: *const ResidualPlan, matrixStream: u32, jpeg: maybe *JpegCoefficients) fail
        where ends .matrices.rules
        where ends .matrices.steps
        where ends .passes
    {
        try .matrices.read(input, shared, matrixStream)
        if jpeg
        {
            try .checkJpeg()
            jpeg.prepareScales(.matrices.steps.toSlice())
        }

        var used: [BlockShapeCount] bool
        for shape in .shapes
        {
            used[shape / 2] = true
        }

        for shape, kind in BlockShapes where used[kind]
        {
            try .matrices.prepare(shape.matrix)
            .natural.prepare(shape.order)
        }

        .histograms = 1 + try input.read(32 - Math.leadingZeros(frame.groupCount() - 1))
        let contexts = cast(u64, .histograms) * .contexts.total()
        if contexts > 1_u64 << 24
        {
            fail UnsupportedFormatError{"JPEG XL frame exceeds the coefficient context limit"}
        }

        for frame.passes.count
        {
            var pass: PassCode
            pass.orders = try readPassOrders(input, ref .natural)
            pass.coding = try readEntropy(input, cast(u32, contexts))
            .passes.add(#move pass)
        }
    }

    // Derives the edge filter strength of every block.
    internal mtd const filterStrengths(frame: *const FrameHeader)->FloatPlane
    {
        var result = makePlane(frame.blockWidth, frame.blockHeight)
        let filter = ref frame.filter
        let scale  = cast(f32, .globalScale) / 65536
        for y in frame.blockHeight
        {
            for x in frame.blockWidth
            {
                let place = cast(u64, y) * frame.blockWidth + x
                let shape = .shapes[place]
                if not (shape & 1)
                {
                    continue
                }

                let base  = filter.quantScale / (scale * cast(f32, .strengths[place]) * InverseSigmaNumerator)
                let cover = BlockShapes[shape / 2]
                for row in cover.rows
                {
                    for column in cover.columns
                    {
                        let cell  = place + cast(u64, row) * frame.blockWidth + column
                        let sigma = Math.min(base * filter.sharpness[.sharpness[cell]], -1e-4_f32)
                        result.row(y + row)[x + column] = 1 / sigma
                    }
                }
            }
        }

        return #move result
    }
}

const FrequencyBuckets: [64] u8 = [0, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 15, 16, 16, 17, 17, 18, 18, 19, 19, 20, 20, 21, 21, 22, 22,
                                   23, 23, 23, 23, 24, 24, 24, 24, 25, 25, 25, 25, 26, 26, 26, 26, 27, 27, 27, 27, 28, 28, 28, 28, 29, 29, 29, 29, 30, 30, 30, 30]
const RemainingBuckets: [64] u8 = [0, 0, 31, 62, 62, 93, 93, 93, 93, 123, 123, 123, 123, 152, 152, 152, 152, 152, 152, 152, 152, 180, 180, 180, 180, 180, 180, 180, 180, 180, 180, 180,
                                   180, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206]

struct PassReader
{
    run:     ResidualRun
    base:    u32            // First context of the selected histogram set.
    nonzero: Array!{u8}     // Remaining coefficients of the blocks above and to the left, by channel.
}

// Buffers reused by the groups of one lane.
internal struct BlockScratch
{
    quantized: Array!{s32}
    samples:   Array!{f32}
    work:      Array!{f32}
}

internal struct GroupArea
{
    left, top, width, height: u32     // In blocks.
}

struct BlockPlace
{
    x, y:  u32
    kind:  u32
    cells: u32
    level: u32
}

func readCoefficients(blocks: *const VarBlocks, frame: *const FrameHeader, pass: u32, reader: *PassReader, input: *BitInput, area: GroupArea, place: BlockPlace, channel: u32, target: [*] s32) fail
{
    let coding    = ref blocks.passes[pass].coding
    let shape     = BlockShapes[place.kind]
    let x         = place.x >> frame.chroma[channel][0]
    let y         = place.y >> frame.chroma[channel][1]
    let near      = reader.nonzero.storage() + (channel * 32 + y) * 32 + x
    var predicted = 32_u32
    if x and y
    {
        predicted = (cast(u32, (near - 1)[0]) + (near - 32)[0] + 1) / 2
    }
    else if x
    {
        predicted = (near - 1)[0]
    }
    else if y
    {
        predicted = (near - 32)[0]
    }

    let contexts = ref blocks.contexts
    let line     = cast(u64, area.top + place.y) * frame.blockWidth + area.left
    let strength = blocks.strengths[line + x]
    var bucket: u32
    for limit in contexts.strengths where strength > limit
    {
        bucket += 1
    }

    var index = channel < 2 ? channel ^ 1 : 2
    index = index * BlockOrderCount + shape.order
    index = index * (cast(u32, contexts.strengths.count) + 1) + bucket
    index = index * contexts.lowCount + blocks.lowContext[line + place.x]
    let context = contexts.map[index]
    let group   = predicted < 8 ? predicted : 4 + Math.min(predicted, 64) / 2
    let size    = place.cells * 64
    var left    = try reader.run.readUnsigned(input, coding, reader.base + group * contexts.count + context, Swag.U32.Max)
    if left > size - place.cells
    {
        fail InvalidFormatError{"JPEG XL block declares too many coefficients"}
    }

    let share = cast(u8, (left + place.cells - 1) >> place.level)
    for row in shape.rows
    {
        for column in shape.columns
        {
            (near + 32 * cast(u32, row) + column)[0] = share
        }
    }

    let custom   = ref blocks.passes[pass].orders.custom[shape.order][channel]
    let order    = custom.count ? custom.storage() : blocks.natural.kinds[shape.order].storage()
    let density  = reader.base + contexts.count * NonzeroBuckets + DensityContexts * context
    let shift    = frame.passes.shift[pass]
    var previous = cast(u32, left <= size / 16)
    var k        = place.cells
    while left
    {
        // The density contexts only cover blocks that can still hold the announced coefficients.
        if left > size - k
        {
            fail InvalidFormatError{"JPEG XL block ends before its last coefficient"}
        }

        let remaining = (left + place.cells - 1) >> place.level
        let state     = (cast(u32, RemainingBuckets[remaining]) + FrequencyBuckets[k >> place.level]) * 2 + previous
        let value     = try reader.run.readUnsigned(input, coding, density + state, Swag.U32.Max)
        previous = cast(u32, value != 0)
        if value
        {
            let position = order[k]
            target[position] = target[position] + #wrap cast #bit(s32, (cast #bit(u32, unzigzag(value)) << shift))
            left -= 1
        }

        k += 1
    }
}

// Reads one group from all its passes and writes the reconstructed samples.
internal func readBlockGroup(blocks: *const VarBlocks, frame: *const FrameHeader, inputs: [..] *BitInput, area: GroupArea, rounding: [4] f32, planes: *ColorPlanes, scratch: *BlockScratch, jpeg: maybe *JpegCoefficients) fail
    where ends scratch.quantized
    where ends scratch.samples
    where ends scratch.work
{
    const ReadingOrder: [3] u32 = [1, 0, 2]
    let selectorBits = 32 - Math.leadingZeros(blocks.histograms - 1)
    var readers: Array!{PassReader}
    for input, pass in inputs
    {
        let selected = try input.read(selectorBits)
        if selected >= blocks.histograms
        {
            fail InvalidFormatError{"JPEG XL group selects an invalid histogram set"}
        }

        let coding = ref blocks.passes[pass].coding
        var reader = PassReader{base: selected * blocks.contexts.total()}
        reader.run = {state: try beginEntropy(input, coding)}
        reader.run.init(coding, Swag.U32.Max, 0)
        reader.nonzero.resize(3 * 32 * 32)
        readers.add(#move reader)
    }

    if not scratch.work.capacity
    {
        scratch.quantized.reserve(3 * MaximumBlockArea)
        scratch.samples.reserve(3 * MaximumBlockArea)
        scratch.work.reserve(MaximumBlockArea)
    }

    let quantized = scratch.quantized.storage()
    let samples   = scratch.samples.storage()
    let work      = scratch.work.storage()
    let xScale    = Math.pow(0.8_f32, cast(f32, frame.xScale) - 2)
    let bScale    = Math.pow(0.8_f32, cast(f32, frame.bScale) - 2)
    let one       = splatWide(1_f32)
    let excess    = splatWide(rounding[3])
    for y in area.height
    {
        for x in area.width
        {
            let cell = cast(u64, area.top + y) * frame.blockWidth + area.left + x
            let mark = blocks.shapes[cell]
            if not (mark & 1)
            {
                continue
            }

            let kind  = cast(u32, mark / 2)
            let shape = BlockShapes[kind]
            let cells = cast(u32, shape.columns) * shape.rows
            let size  = cells * 64
            let place = BlockPlace{x, y, kind, cells, 31 - Math.leadingZeros(cells)}
            Memory.clear(quantized, cast(u64, size) * 3 * #sizeof(s32))
            for channel in ReadingOrder
            {
                let columnMask = (1_u32 << frame.chroma[channel][0]) - 1
                let rowMask    = (1_u32 << frame.chroma[channel][1]) - 1
                if (x & columnMask) or (y & rowMask)
                {
                    continue
                }

                for ref reader, pass in readers
                {
                    try readCoefficients(blocks, frame, cast(u32, pass), reader, inputs[pass], area, place, channel, quantized + channel * size)
                }
            }

            let tile = (area.top + y) / 8 * blocks.tileColumns + (area.left + x) / 8
            if jpeg
            {
                if kind != Block8x8
                {
                    fail InvalidFormatError{"JPEG XL block size does not occur in a JPEG"}
                }

                let ratios: [2] s32 = [blocks.ratios[0][tile], blocks.ratios[1][tile]]
                try jpeg.storeBlock(frame, area.left + x, area.top + y, ratios, quantized)
                continue
            }

            let strength = 65536 / cast(f32, blocks.globalScale) / cast(f32, blocks.strengths[cell])
            let matrix   = blocks.matrices.scales[shape.matrix].storage()
            for channel in ReadingOrder
            {
                let columnShift = frame.chroma[channel][0]
                let rowShift    = frame.chroma[channel][1]
                if (x & ((1_u32 << columnShift) - 1)) or (y & ((1_u32 << rowShift) - 1))
                {
                    continue
                }

                let source = quantized + channel * size
                let target = samples + channel * size
                let scales = matrix + channel * size
                let factor = splatWide(strength * (channel == 0 ? xScale : (channel == 2 ? bScale : 1)))
                let bias   = splatWide(rounding[channel])
                let luma   = samples + size
                let ratio  = splatWide(channel == 1 ? 0 : blocks.ratioFor(channel / 2, blocks.ratios[channel / 2][tile]))
                var k: u32
                while k < size
                {
                    let value  = toFloats(loadWide(source + k))
                    let small  = value * bias
                    let large  = value - excess / value
                    let level  = Simd.select(Math.abs(value) <= one, small, large)
                    var sample = level * loadWide(scales + k) * factor
                    if channel != 1
                    {
                        sample += loadWide(luma + k) * ratio
                    }

                    Simd.store(target + k, sample)
                    k += 8
                }
            }

            for channel in 3_u32
            {
                let columnShift = frame.chroma[channel][0]
                let rowShift    = frame.chroma[channel][1]
                if (x & ((1_u32 << columnShift) - 1)) or (y & ((1_u32 << rowShift) - 1))
                {
                    continue
                }

                let column = (area.left + x) >> columnShift
                let row    = (area.top + y) >> rowShift
                let low    = ref blocks.low[channel]
                let plane  = ref (deref planes)[channel]
                let block  = samples + channel * size
                placeLowFrequencies(kind, low.row(row) + column, low.stride, block)
                invertBlock(kind, block, plane.row(row * 8) + column * 8, plane.stride, work)
            }
        }
    }

    for ref reader, pass in readers
    {
        try finishEntropy(reader.run.state, ref blocks.passes[pass].coding)
    }
}
