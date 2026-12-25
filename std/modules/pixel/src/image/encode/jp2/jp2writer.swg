//! Role: Writes JPEG 2000 Part 1 images with reversible 5/3 and irreversible 9/7 wavelets.

#global namespace Jp2
#global private

using Swag, Core, Core.Errors

public enum Compression
{
    Lossless
    Lossy
}

// Controls the transform, quantization and tiling of JP2 output.
public struct EncodeOptions
{
    public
    {
        maximumLevels = 4_u32
        tileSide      = 512_u32
        compression   = Compression.Lossless

        // Lossy quality ranges from one to one hundred. The encoder sets quantization steps.
        quality = 85_u8
    }
}

internal struct Encoder {}
internal struct CodestreamEncoder {}

private const EncoderSignature: [12] u8 = [0, 0, 0, 12, 'j', 'P', ' ', ' ', 13, 10, 0x87, 10]
private const BlockSide = 64_u32
private const GuardBits = 3_u32

// Euclidean norms of the separable 9/7 synthesis impulse responses. Each level
// expands the previous one with the low-pass synthesis filter from Annex F.
private const LowLowNorm: [11] f32 = [1.0, 1.9659073, 4.1224100, 8.4167442, 16.935572, 33.924927,
                                      67.877165, 135.76805, 271.54296, 543.08936, 1086.1804]
private const AxisNorm: [11] f32 = [1.0, 1.0112865, 1.9968125, 4.1833673, 8.5341155, 17.166726,
                                    34.385202, 68.796663, 137.60651, 275.21962, 550.44255]
private const DiagonalNorm: [11] f32 = [1.0, 0.5202180, 0.9672158, 2.0792556, 4.3004823, 8.6867239,
                                        17.418849, 34.860786, 69.733172, 139.47215, 278.94721]
private const EncodeOrientations: [4] Jp2Tier1.Orientation = [.LL, .HL, .LH, .HH]

private struct QuantizationSpec
{
    encoded:     u16
    inverseStep: f32
}

private struct WritePlan
{
    width, height:  u32
    channels, precision, levels, tileSide: u32
    tilesX, tilesY: u32
    swapped:        bool
    lossyColors:    u32
    quantization:   [31] QuantizationSpec
}

private func integerPrecision(format: PixelFormat)->u32 fail
{
    switch format
    {
    case .Gray8, .GrayAlpha8, .RGB8, .BGR8, .RGBA8, .BGRA8: return 8
    case .Gray16, .GrayAlpha16, .RGB16, .RGBA16: return 16
    default: fail UnsupportedFormatError{"JPEG 2000 encoder needs packed 8-bit or 16-bit integers"}
    }
}

private func quantizationSpec(precision, gain: u32, step: f32)->QuantizationSpec
{
    // T.800 Annex E represents each step with an eleven-bit fractional mantissa.
    let bits     = cast #bit(u32, step)
    let power    = cast(s32, (bits >> 23) & 255) - 127
    let exponent = cast(u32, cast(s32, precision + gain) - power)
    let fraction = (bits >> 12) & 2047
    let actual   = cast #bit(f32, bits & 0xFFFF_F000)
    return {cast(u16, (exponent << 11) | fraction), 1.0 / actual}
}

private func makeWritePlan(image: *const Image, options: EncodeOptions)->WritePlan fail
{
    if options.tileSide < 64 or options.tileSide > 1024 or (options.tileSide & (options.tileSide - 1))
    {
        fail BadParameterError{"JPEG 2000 tile side must be a power of two between 64 and 1024"}
    }

    let p      = try integerPrecision(image.pixelFormat)
    let width  = cast(u32, image.width)
    let height = cast(u32, image.height)
    let tile   = options.tileSide
    let tilesX = (width + tile - 1) / tile
    let tilesY = (height + tile - 1) / tile
    if cast(u64, tilesX) * tilesY > Swag.U16.Max
    {
        fail UnsupportedFormatError{"JPEG 2000 image needs more than 65,535 tiles"}
    }

    let shortest    = Math.min(Math.min(width, height), tile)
    let levels      = Math.min(options.maximumLevels, 31 - Math.leadingZeros(shortest))
    let swapped     = image.pixelFormat == .BGR8 or image.pixelFormat == .BGRA8
    let channels    = image.pixelFormat.bitsPerPixel() / p
    let lossy       = options.compression == .Lossy
    let lossyColors = lossy ? (channels <= 2 ? 1_u32 : 3_u32) : 0_u32
    var result      = WritePlan{width, height, channels, p, levels, tile, tilesX, tilesY, swapped, lossyColors}
    if lossy
    {
        if not options.quality or options.quality > 100
        {
            fail BadParameterError{"lossy JPEG 2000 quality must be between 1 and 100"}
        }

        let scale = cast(f32, 1_u32 << (p - 8))
        let step  = scale * 0.25 * Math.pow(2.0_f32, cast(f32, 100 - options.quality) / 12.0)
        result.quantization[0] = quantizationSpec(p, 0, step / LowLowNorm[levels])
        for resolution in levels
        {
            let index = 1 + resolution * 3
            let depth = levels - resolution
            result.quantization[index]     = quantizationSpec(p, 1, step / AxisNorm[depth])
            result.quantization[index + 1] = result.quantization[index]
            result.quantization[index + 2] = quantizationSpec(p, 2, step / DiagonalNorm[depth])
        }
    }

    return result
}

#[Swag.Inline]
private func word(output: *ConcatBuffer, value: u16) => output.addBigEndian(value)

#[Swag.Inline]
private func long(output: *ConcatBuffer, value: u32) => output.addBigEndian(value)

private func writeJp2Header(output: *ConcatBuffer, plan: *const WritePlan)
{
    output.addBytes(EncoderSignature[until EncoderSignature.count])
    long(output, 20)
    output.addBytes("ftypjp2 ")
    long(output, 0)
    output.addBytes("jp2 ")

    let alpha       = plan.channels == 2 or plan.channels == 4
    let definitions = alpha ? 10 + plan.channels * 6 : 0_u32
    long(output, 45 + definitions)
    output.addBytes("jp2h")
    long(output, 22)
    output.addBytes("ihdr")
    long(output, plan.height)
    long(output, plan.width)
    word(output, cast(u16, plan.channels))
    output.addBytes([cast(u8, plan.precision - 1), 7, 0, 0])

    long(output, 15)
    output.addBytes("colr")
    output.addBytes([1_u8, 0, 0])
    long(output, plan.channels <= 2 ? 17 : 16)
    if alpha
    {
        long(output, definitions)
        output.addBytes("cdef")
        word(output, cast(u16, plan.channels))
        for c in plan.channels - 1
        {
            word(output, cast(u16, c))
            word(output, 0)
            word(output, cast(u16, c + 1))
        }

        word(output, cast(u16, plan.channels - 1))
        word(output, 1)
        word(output, 0)
    }

    // The final codestream box extends to the end of the file.
    long(output, 0)
    output.addBytes("jp2c")
}

private func writeReversibleQuantization(output: *ConcatBuffer, precision, levels: u32)
{
    output.addNative(cast(u8, GuardBits << 5))
    output.addNative(cast(u8, precision << 3))
    for levels
    {
        let axis     = cast(u8, (precision + 1) << 3)
        let diagonal = cast(u8, (precision + 2) << 3)
        output.addBytes([axis, axis, diagonal])
    }
}

private func writeCodestreamHeader(output: *ConcatBuffer, plan: *const WritePlan)
{
    word(output, 0xFF4F)
    word(output, 0xFF51)
    word(output, cast(u16, 38 + 3 * plan.channels))
    word(output, 0)
    long(output, plan.width)
    long(output, plan.height)
    long(output, 0)
    long(output, 0)
    long(output, plan.tileSide)
    long(output, plan.tileSide)
    long(output, 0)
    long(output, 0)
    word(output, cast(u16, plan.channels))
    for plan.channels
    {
        output.addBytes([cast(u8, plan.precision - 1), 1, 1])
    }

    word(output, 0xFF52)
    word(output, 12)
    output.addBytes([0_u8, 0, 0, 1, cast(u8, plan.channels >= 3), cast(u8, plan.levels), 4, 4, 0, cast(u8, not plan.lossyColors)])
    let separateAlpha = plan.lossyColors != 0 and plan.lossyColors < plan.channels
    if separateAlpha
    {
        // COC keeps the alpha wavelet reversible while using the default packet layout.
        word(output, 0xFF53)
        word(output, 9)
        output.addBytes([cast(u8, plan.lossyColors), 0, cast(u8, plan.levels), 4, 4, 0, 1])
    }

    word(output, 0xFF5C)
    if plan.lossyColors
    {
        let bands = 1 + 3 * plan.levels
        word(output, cast(u16, 3 + 2 * bands))
        output.addNative(cast(u8, (GuardBits << 5) | 2))
        for band in bands
        {
            word(output, plan.quantization[band].encoded)
        }

        if separateAlpha
        {
            word(output, 0xFF5D)
            word(output, cast(u16, 5 + 3 * plan.levels))
            output.addNative(cast(u8, plan.lossyColors))
            writeReversibleQuantization(output, plan.precision, plan.levels)
        }
    }
    else
    {
        word(output, cast(u16, 4 + 3 * plan.levels))
        writeReversibleQuantization(output, plan.precision, plan.levels)
    }
}

private func loadTile!{T, Lossy: bool}(image: *const Image, plan: *const WritePlan, left, top, width, height: u32)->[4] Array!{s32}
{
    let count    = cast(u64, width) * height
    let channels = plan.channels
    let middle   = 1_s32 << (plan.precision - 1)
    var result: #returntype
    for c in channels
    {
        result[c].reserve(count)
        result[c].count = count
    }

    let stride = cast(u64, image.rowStride)
    let data   = image.pixels.storage()
    for y in height
    {
        let row   = cast([*] const T, data + cast(u64, plan.height - 1 - top - y) * stride) + cast(u64, left) * channels
        let start = cast(u64, y) * width
        for x in width
        {
            let at = x * channels
            let destinationIndex = start + x
            if channels >= 3
            {
                let a    = cast(s32, row[at]) - middle
                let g    = cast(s32, row[at + 1]) - middle
                let b    = cast(s32, row[at + 2]) - middle
                let red  = plan.swapped ? b : a
                let blue = plan.swapped ? a : b
                #static if Lossy
                {
                    let y  = 0.299_f32 * cast(f32, red) + 0.587_f32 * cast(f32, g) + 0.114_f32 * cast(f32, blue)
                    let cb = (cast(f32, blue) - y) * (1.0_f32 / 1.772)
                    let cr = (cast(f32, red) - y) * (1.0_f32 / 1.402)
                    result[0][destinationIndex] = cast #bit(s32, y)
                    result[1][destinationIndex] = cast #bit(s32, cb)
                    result[2][destinationIndex] = cast #bit(s32, cr)
                }
                else
                {
                    result[0][destinationIndex] = (red + 2 * g + blue) >> 2
                    result[1][destinationIndex] = blue - g
                    result[2][destinationIndex] = red - g
                }

                if channels == 4
                {
                    result[3][destinationIndex] = cast(s32, row[at + 3]) - middle
                }
            }
            else
            {
                #static if Lossy
                {
                    result[0][destinationIndex] = cast #bit(s32, cast(f32, cast(s32, row[at]) - middle))
                }
                else
                {
                    result[0][destinationIndex] = cast(s32, row[at]) - middle
                }

                if channels == 2
                {
                    result[1][destinationIndex] = cast(s32, row[at + 1]) - middle
                }
            }
        }
    }

    return #move result
}

private struct EncodedBand
{
    blocks: Array!{Jp2Tier1.EncodedCodeBlock}
    columns, rows, nominalPlanes: u32
}

private func encodeBand(plane: [..] const s32, stride, left, top, width, height, orientation, nominalPlanes: u32)->EncodedBand
{
    var result = EncodedBand{nominalPlanes: nominalPlanes}
    if not width or not height
    {
        return #move result
    }

    result.columns = (width + BlockSide - 1) / BlockSide
    result.rows    = (height + BlockSide - 1) / BlockSide
    result.blocks.reserve(result.columns * result.rows)
    for y in result.rows
    {
        let blockY = y * BlockSide
        let h      = Math.min(height - blockY, BlockSide)
        for x in result.columns
        {
            let blockX = x * BlockSide
            let w      = Math.min(width - blockX, BlockSide)
            let start  = (cast(u64, top) + blockY) * stride + left + blockX
            var block  = Jp2Tier1.encodeBlock(plane[start to], w, h, EncodeOrientations[orientation], stride)
            result.blocks.add(#move block)
        }
    }

    return #move result
}

private func writeBandHeader(writer: *PacketWriter, band: *const EncodedBand) fail
{
    if not band.blocks.count
    {
        return
    }

    var includeValues, zeroValues: Array!{u32}
    includeValues.reserve(band.blocks.count)
    zeroValues.reserve(band.blocks.count)
    for ref block in band.blocks
    {
        if block.planes > band.nominalPlanes
        {
            fail InvalidFormatError{"JPEG 2000 coefficient exceeds its nominal precision"}
        }

        includeValues.add(block.passes ? 0_u32 : 1_u32)
        zeroValues.add(block.passes ? band.nominalPlanes - block.planes : Swag.U32.Max)
    }

    var inclusion, zeroPlanes: WriteTagTree
    inclusion.init(includeValues.toSlice(), band.columns, band.rows)
    zeroPlanes.init(zeroValues.toSlice(), band.columns, band.rows)
    for ref block, index in band.blocks
    {
        let leaf = cast(u32, index)
        inclusion.writeBelow(writer, leaf, 1)
        if block.passes
        {
            zeroPlanes.writeBelow(writer, leaf, band.nominalPlanes - block.planes + 1)
            writer.passes(block.passes)
            writer.segmentLength(cast(u32, block.bytes.count), block.passes)
        }
    }
}

private func writePacket(output: *ConcatBuffer, bands: [..] const EncodedBand) fail
{
    var present: bool
    for ref band in bands
    {
        for ref block in band.blocks
        {
            present = present or block.passes != 0
        }
    }

    if not present
    {
        output.addNative(0_u8)
        return
    }

    var writer: PacketWriter
    writer.bit(true)
    for ref band in bands
    {
        try writeBandHeader(ref writer, band)
    }

    writer.finish()
    output.addBytes(writer.bytes.toSlice())
    for ref band in bands
    {
        for ref block in band.blocks
        {
            output.addBytes(block.bytes.toSlice(), false)
        }
    }
}

private func transformTileComponent(plane: [..] s32, width, height, component: u32, plan: *const WritePlan)
{
    if component < plan.lossyColors
    {
        // Both sample representations occupy four bytes and share the tile allocation.
        let samples = Swag.makeSlice(cast([*] f32, plane.buffer), plane.count)
        forward97(samples, width, height, plan.levels)
    }
    else
    {
        forward53(plane, width, height, plan.levels)
    }
}

private func quantizeBand(plane: [..] s32, stride, x, y, width, height: u32, quant: QuantizationSpec)
{
    for row in height
    {
        let samples = plane.buffer + cast(u64, y + row) * stride + x
        for column in width
        {
            let coefficient = cast #bit(f32, samples[column])

            // Truncation toward zero gives the dead zone on either side of zero.
            samples[column] = cast(s32, coefficient * quant.inverseStep)
        }
    }
}

private func encodeComponentPacket(output: *ConcatBuffer, plan: *const WritePlan, plane: [..] s32, width, height, resolution, component: u32) fail
{
    let shift     = plan.levels - resolution
    let round     = (1_u32 << shift) - 1
    let w         = (width + round) >> shift
    let h         = (height + round) >> shift
    let lowWidth  = (w + 1) / 2
    let lowHeight = (h + 1) / 2
    let count     = resolution ? 3_u32 : 1_u32
    var bands: [3] EncodedBand
    for b in count
    {
        let orientation = resolution ? b + 1 : 0_u32
        let highX       = (orientation & 1) != 0
        let highY       = (orientation & 2) != 0
        let left        = highX ? lowWidth : 0_u32
        let top         = highY ? lowHeight : 0_u32
        let bandWidth   = resolution ? (highX ? w / 2 : lowWidth) : w
        let bandHeight  = resolution ? (highY ? h / 2 : lowHeight) : h
        let gain        = cast(u32, highX) + cast(u32, highY)
        var exponent    = plan.precision + gain
        if component < plan.lossyColors
        {
            let spec = plan.quantization[resolution ? 1 + 3 * (resolution - 1) + b : 0_u32]
            exponent = spec.encoded >> 11
            quantizeBand(plane, width, left, top, bandWidth, bandHeight, spec)
        }

        bands[b] = encodeBand(plane, width, left, top, bandWidth, bandHeight, orientation, exponent + GuardBits - 1)
    }

    try writePacket(output, bands[until count])
}

private func appendChunks(output: *ConcatBuffer, source: *const ConcatBuffer)
{
    for bucket in deref source where bucket.count
    {
        output.addBytes(Swag.makeSlice(bucket.data, bucket.count), false)
    }
}

private struct ComponentWriteWork
{
    plan:          *const WritePlan
    allocator:     maybe IAllocator
    width, height: u32
}

private func encodePackets(output: *ConcatBuffer, plan: *const WritePlan, planes: *[4] Array!{s32}, width, height: u32, useComponents: bool) fail
{
    let workers = useComponents and cast(u64, width) * height >= 96_000 ?
                  Math.min(plan.channels, Swag.workerCount()) : 1_u32
    let allocator = workers > 1 ? Memory.workerAllocator() : null
    if not allocator
    {
        for c in plan.channels
        {
            transformTileComponent((deref planes)[c].toSlice(), width, height, c, plan)
        }

        for r in plan.levels + 1
        {
            for c in plan.channels
            {
                try encodeComponentPacket(output, plan, (deref planes)[c].toSlice(), width, height, r, c)
            }
        }

        return
    }

    // Components are processed independently but emitted in resolution/component order.
    const MaximumResolutions = 11
    var packets: [4 * MaximumResolutions] ConcatBuffer
    var planeLanes  = Swag.lanesOf((deref planes)[until plan.channels], 1, workers)
    var packetLanes = Swag.lanesOf(packets[until plan.channels * MaximumResolutions], MaximumResolutions, workers)
    let work        = ComponentWriteWork{plan, allocator, width, height}
    let input       = ref work
    var tasks:   Swag.TaskGroup
    for lane in planeLanes.count()
    {
        let inputs  = planeLanes.take()
        let outputs = packetLanes.take()
        let first   = cast(u32, planeLanes.firstRow(lane))
        tasks.spawn(func|inputs, outputs, first, input|() fail
        {
            Memory.withAllocator(input.allocator)
            {
                let format = input.plan
                for i in cast(u32, inputs.count)
                {
                    let plane = inputs[i].toSlice()
                    transformTileComponent(plane, input.width, input.height, first + i, format)
                    for r in format.levels + 1
                    {
                        try encodeComponentPacket(ref outputs[i * MaximumResolutions + r], format, plane, input.width, input.height, r, first + i)
                    }
                }
            }
        })
    }

    try tasks.join()
    for r in plan.levels + 1
    {
        for c in plan.channels
        {
            appendChunks(output, ref packets[c * MaximumResolutions + r])
        }
    }
}

private func encodeTile(output: *ConcatBuffer, image: *const Image, plan: *const WritePlan, tileX, tileY: u32, useComponents = false) fail
{
    let left   = tileX * plan.tileSide
    let top    = tileY * plan.tileSide
    let width  = Math.min(plan.tileSide, plan.width - left)
    let height = Math.min(plan.tileSide, plan.height - top)
    var planes: [4] Array!{s32}
    if plan.precision == 8
    {
        planes = plan.lossyColors ? loadTile!{u8, true}(image, plan, left, top, width, height) :
                 loadTile!{u8, false}(image, plan, left, top, width, height)
    }
    else
    {
        planes = plan.lossyColors ? loadTile!{u16, true}(image, plan, left, top, width, height) :
                 loadTile!{u16, false}(image, plan, left, top, width, height)
    }

    let start = output.count()
    word(output, 0xFF90)
    word(output, 10)
    word(output, cast(u16, tileY * plan.tilesX + tileX))
    let partLength = cast(*u32, output.reserveInPlace(4))
    output.addBytes([0_u8, 1])
    word(output, 0xFF93)
    try encodePackets(output, plan, ref planes, width, height, useComponents)
    let length = output.count() - start
    if length > Swag.U32.Max
    {
        fail UnsupportedFormatError{"JPEG 2000 tile part exceeds four gigabytes"}
    }

    deref partLength = Math.nativeToBigEndian(cast(u32, length))
}

private struct TileWriteWork
{
    image:  *const Image
    plan:   *const WritePlan
    chunks: [*] ConcatBuffer
}

private func encodeTiles(output: *ConcatBuffer, image: *const Image, plan: *const WritePlan) fail
{
    const MaxWorkers        = 4_u32
    const MinParallelPixels = 400_000_u64
    const ScratchBudget     = 128_u64 * 1024 * 1024
    let count         = plan.tilesX * plan.tilesY
    let pixels        = cast(u64, plan.width) * plan.height
    let tilePixels    = cast(u64, Math.min(plan.tileSide, plan.width)) * Math.min(plan.tileSide, plan.height)
    let scratch       = tilePixels * (plan.channels * 4 + 8)
    let budgetWorkers = cast(u32, ScratchBudget / scratch)
    let workers       = Math.min(Math.min(count, budgetWorkers), Math.min(Swag.workerCount(), MaxWorkers))
    let allocator     = Memory.workerAllocator()
    if pixels < MinParallelPixels or
       workers < 2 or
       not allocator
    {
        for tile in count
        {
            try encodeTile(output, image, plan, tile % plan.tilesX, tile / plan.tilesX, true)
        }

        return
    }

    const MaxBatch = MaxWorkers * 2
    var chunks: [MaxBatch] ConcatBuffer
    let work  = TileWriteWork{image, plan, chunks.buffer}
    let input = ref work
    let batch = plan.tileSide <= 512 ? workers * 2 : workers
    var first:  u32
    while first < count
    {
        let active = Math.min(batch, count - first)
        var cursor: u32
        let next   = ref cursor
        var tasks:  Swag.TaskGroup
        for Math.min(workers, active)
        {
            tasks.spawn(func|input, next, active, first, allocator|() fail
            {
                Memory.withAllocator(allocator)
                {
                    let width = input.plan.tilesX
                    while true
                    {
                        let at = Swag.atomicAdd(next, 1_u32)
                        if at >= active
                        {
                            break
                        }

                        let tile = first + at
                        try encodeTile(ref input.chunks[at], input.image, input.plan, tile % width, tile / width)
                    }
                }
            })
        }

        try tasks.join()
        for lane in active
        {
            let chunk = ref chunks[lane]
            appendChunks(output, chunk)
            chunk.clear()
        }

        first += active
    }
}

private func writeJpeg2000(buf: *ConcatBuffer, img: *const Image, options: maybe any, container: bool) fail
{
    var settings: EncodeOptions
    if options
    {
        if Swag.kindOf(options) != EncodeOptions
        {
            fail BadParameterError{"JPEG 2000 encoder options must be Jp2.EncodeOptions"}
        }

        settings = deref cast(*const EncodeOptions, options.buffer)
    }

    let plan = try makeWritePlan(img, settings)
    if container
    {
        writeJp2Header(buf, ref plan)
    }
    else if plan.channels != 1 and plan.channels != 3
    {
        fail UnsupportedFormatError{"raw JPEG 2000 codestreams need grayscale or RGB without alpha"}
    }

    writeCodestreamHeader(buf, ref plan)
    try encodeTiles(buf, img, ref plan)
    word(buf, 0xFFD9)
}

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat => {"JPEG 2000", ".jp2"}

    mtd impl encode(buf: *ConcatBuffer, img: Image, options: maybe any) fail
    {
        try writeJpeg2000(buf, ref img, options, true)
    }
}

internal impl IImageEncoder for CodestreamEncoder
{
    mtd impl format()->ImageFormat => {"JPEG 2000 codestream", ".j2k;.j2c;.jpc"}

    mtd impl encode(buf: *ConcatBuffer, img: Image, options: maybe any) fail
    {
        try writeJpeg2000(buf, ref img, options, false)
    }
}
