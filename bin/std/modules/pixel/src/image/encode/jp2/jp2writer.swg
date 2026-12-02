//! Role: Writes lossless JPEG 2000 Part 1 images with reversible 5/3 wavelets.

#global namespace Jp2
#global private

using Swag, Core, Core.Errors

// Controls the maximum decomposition depth and the square tile size for JP2 output.
public struct EncodeOptions
{
    public
    {
        maximumLevels = 4_u32
        tileSide      = 512_u32
    }
}

internal struct Encoder {}

private const EncoderSignature: [12] u8 = [0, 0, 0, 12, 'j', 'P', ' ', ' ', 13, 10, 0x87, 10]
private const BlockSide = 64_u32
private const GuardBits = 3_u32
private const EncodeOrientations: [4] Jp2Tier1.Orientation = [.LL, .HL, .LH, .HH]

private struct WritePlan
{
    width, height: u32
    channels, precision, levels, tileSide: u32
    tilesX, tilesY: u32
    swapped: bool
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

private func makeWritePlan(image: const *Image, options: EncodeOptions)->WritePlan fail
{
    if options.tileSide < 64 or options.tileSide > 1024 or (options.tileSide & (options.tileSide - 1))
    {
        fail BadParameterError{"JPEG 2000 tile side must be a power of two between 64 and 1024"}
    }

    let p = try integerPrecision(image.pixelFormat)
    let width  = cast(u32, image.width)
    let height = cast(u32, image.height)
    let tile = options.tileSide
    let tilesX = (width + tile - 1) / tile
    let tilesY = (height + tile - 1) / tile
    if cast(u64, tilesX) * tilesY > Swag.U16.Max
    {
        fail UnsupportedFormatError{"JPEG 2000 image needs more than 65,535 tiles"}
    }

    let shortest = Math.min(Math.min(width, height), tile)
    let levels = Math.min(options.maximumLevels, 31 - Math.leadingZeros(shortest))
    let swapped = image.pixelFormat == .BGR8 or image.pixelFormat == .BGRA8
    return {width, height, image.pixelFormat.bitsPerPixel() / p, p, levels, tile, tilesX, tilesY, swapped}
}

#[Swag.Inline]
private func word(output: *ConcatBuffer, value: u16) => output.addNative(Math.nativeToBigEndian(value))

#[Swag.Inline]
private func long(output: *ConcatBuffer, value: u32) => output.addNative(Math.nativeToBigEndian(value))

private func writeJp2Header(output: *ConcatBuffer, plan: const *WritePlan)
{
    output.addBytes(EncoderSignature[until EncoderSignature.count])
    long(output, 20)
    output.addBytes("ftypjp2 ")
    long(output, 0)
    output.addBytes("jp2 ")

    let alpha = plan.channels == 2 or plan.channels == 4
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

private func writeCodestreamHeader(output: *ConcatBuffer, plan: const *WritePlan)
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
    output.addBytes([0_u8, 0, 0, 1, cast(u8, plan.channels >= 3), cast(u8, plan.levels), 4, 4, 0, 1])
    word(output, 0xFF5C)
    word(output, cast(u16, 4 + 3 * plan.levels))
    output.addNative(cast(u8, GuardBits << 5))
    output.addNative(cast(u8, plan.precision << 3))
    for plan.levels
    {
        let axis = cast(u8, (plan.precision + 1) << 3)
        let diagonal = cast(u8, (plan.precision + 2) << 3)
        output.addBytes([axis, axis, diagonal])
    }
}

private func(T) loadTile(image: const *Image, plan: const *WritePlan, left, top, width, height: u32)->[4] Array!{s32}
{
    let count = cast(u64, width) * height
    let channels = plan.channels
    let middle = 1_s32 << (plan.precision - 1)
    var result: #returntype
    for c in channels
    {
        result[c].reserve(count)
        result[c].count = count
    }

    let stride = cast(u64, image.rowStride)
    let data = image.pixels.storage()
    for y in height
    {
        let row = cast(const [*] T, data + cast(u64, plan.height - 1 - top - y) * stride) + cast(u64, left) * channels
        let start = cast(u64, y) * width
        for x in width
        {
            let at = x * channels
            let destinationIndex = start + x
            if channels >= 3
            {
                let a = cast(s32, row[at]) - middle
                let g = cast(s32, row[at + 1]) - middle
                let b = cast(s32, row[at + 2]) - middle
                let red = plan.swapped ? b : a
                let blue = plan.swapped ? a : b
                result[0][destinationIndex] = (red + 2 * g + blue) >> 2
                result[1][destinationIndex] = blue - g
                result[2][destinationIndex] = red - g
                if channels == 4
                {
                    result[3][destinationIndex] = cast(s32, row[at + 3]) - middle
                }
            }
            else
            {
                result[0][destinationIndex] = cast(s32, row[at]) - middle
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

private func encodeBand(plane: const [..] s32, stride, left, top, width, height, orientation, nominalPlanes: u32)->EncodedBand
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
        let h = Math.min(height - blockY, BlockSide)
        for x in result.columns
        {
            let blockX = x * BlockSide
            let w = Math.min(width - blockX, BlockSide)
            let start = (cast(u64, top) + blockY) * stride + left + blockX
            var block = Jp2Tier1.encodeBlock(plane[start to], w, h, EncodeOrientations[orientation], stride)
            result.blocks.add(#move block)
        }
    }

    return #move result
}

private func writeBandHeader(writer: *PacketWriter, band: const *EncodedBand) fail
{
    if not band.blocks.count
    {
        return
    }

    var includeValues, zeroValues: Array!{u32}
    includeValues.reserve(band.blocks.count)
    zeroValues.reserve(band.blocks.count)
    for &block in band.blocks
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
    for &block, index in band.blocks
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

private func writePacket(output: *ConcatBuffer, bands: const [..] EncodedBand) fail
{
    var present: bool
    for &band in bands
    {
        for &block in band.blocks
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
    for &band in bands
    {
        try writeBandHeader(&writer, band)
    }
    writer.finish()
    output.addBytes(writer.bytes.toSlice())
    for &band in bands
    {
        for &block in band.blocks
        {
            output.addBytes(block.bytes.toSlice(), false)
        }
    }
}

private func encodeComponentPacket(output: *ConcatBuffer, plan: const *WritePlan, plane: const [..] s32,
                                   width, height, resolution: u32) fail
{
    let shift = plan.levels - resolution
    let round = (1_u32 << shift) - 1
    let w = (width + round) >> shift
    let h = (height + round) >> shift
    let lowWidth  = (w + 1) / 2
    let lowHeight = (h + 1) / 2
    let count = resolution ? 3_u32 : 1_u32
    var bands: [3] EncodedBand
    for b in count
    {
        let orientation = resolution ? b + 1 : 0_u32
        let highX = (orientation & 1) != 0
        let highY = (orientation & 2) != 0
        let left = highX ? lowWidth : 0_u32
        let top  = highY ? lowHeight : 0_u32
        let bandWidth  = resolution ? (highX ? w / 2 : lowWidth) : w
        let bandHeight = resolution ? (highY ? h / 2 : lowHeight) : h
        let gain = cast(u32, highX) + cast(u32, highY)
        bands[b] = encodeBand(plane, width, left, top, bandWidth, bandHeight, orientation, plan.precision + gain + GuardBits - 1)
    }
    try writePacket(output, bands[until count])
}

private func appendChunks(output: *ConcatBuffer, source: const *ConcatBuffer)
{
    for bucket in source[] where bucket.count
    {
        output.addBytes(Swag.makeSlice(bucket.data, bucket.count), false)
    }
}

private struct ComponentWriteWork
{
    plan: const *WritePlan
    planes: [*] Array!{s32}
    packets: [*] ConcatBuffer
    width, height: u32
}

private func encodePackets(output: *ConcatBuffer, plan: const *WritePlan, planes: *[4] Array!{s32},
                           width, height: u32, useComponents: bool) fail
{
    let workers = useComponents and cast(u64, width) * height >= 96_000 ?
                  Math.min(plan.channels, Swag.workerCount()) : 1_u32
    let allocator = workers > 1 ? Swag.getContext().allocator : null
    let allocatorType: typeinfo = Swag.Allocator
    if not allocator or Swag.kindOf(allocator) != allocatorType
    {
        for c in plan.channels
        {
            forward53(planes[][c].toSlice(), width, height, plan.levels)
        }
        for r in plan.levels + 1
        {
            for c in plan.channels
            {
                try encodeComponentPacket(output, plan, planes[][c].toSlice(), width, height, r)
            }
        }
        return
    }

    // Components are processed independently but emitted in resolution/component order.
    const MaximumResolutions = 11
    var packets: [4 * MaximumResolutions] ConcatBuffer
    let work = ComponentWriteWork{plan, planes[].buffer, packets.buffer, width, height}
    let input = &work
    var tasks: Swag.TaskGroup
    for lane in workers
    {
        tasks.spawn(func|input, lane, workers, allocator|() fail
        {
            Memory.withAllocator(allocator)
            {
                let format = input.plan
                var c = lane
                while c < format.channels
                {
                    let plane = input.planes[c].toSlice()
                    forward53(plane, input.width, input.height, format.levels)
                    for r in format.levels + 1
                    {
                        try encodeComponentPacket(&input.packets[r * format.channels + c], format,
                                                  plane, input.width, input.height, r)
                    }
                    c += workers
                }
            }
        })
    }
    try tasks.join()
    for at in (plan.levels + 1) * plan.channels
    {
        appendChunks(output, &packets[at])
    }
}

private func encodeTile(output: *ConcatBuffer, image: const *Image, plan: const *WritePlan, tileX, tileY: u32, useComponents = false) fail
{
    let left = tileX * plan.tileSide
    let top  = tileY * plan.tileSide
    let width  = Math.min(plan.tileSide, plan.width - left)
    let height = Math.min(plan.tileSide, plan.height - top)
    var planes: [4] Array!{s32}
    if plan.precision == 8
    {
        planes = loadTile!{u8}(image, plan, left, top, width, height)
    }
    else
    {
        planes = loadTile!{u16}(image, plan, left, top, width, height)
    }
    let start = output.count()
    word(output, 0xFF90)
    word(output, 10)
    word(output, cast(u16, tileY * plan.tilesX + tileX))
    let partLength = cast(*u32, output.reserveInPlace(4))
    output.addBytes([0_u8, 1])
    word(output, 0xFF93)
    try encodePackets(output, plan, &planes, width, height, useComponents)
    let length = output.count() - start
    if length > Swag.U32.Max
    {
        fail UnsupportedFormatError{"JPEG 2000 tile part exceeds four gigabytes"}
    }
    partLength[] = Math.nativeToBigEndian(cast(u32, length))
}

private struct TileWriteWork
{
    image: const *Image
    plan: const *WritePlan
    chunks: [*] ConcatBuffer
}

private func encodeTiles(output: *ConcatBuffer, image: const *Image, plan: const *WritePlan) fail
{
    const MaxWorkers = 4_u32
    const MinParallelPixels = 400_000_u64
    const ScratchBudget = 128_u64 * 1024 * 1024
    let count = plan.tilesX * plan.tilesY
    let pixels = cast(u64, plan.width) * plan.height
    let tilePixels = cast(u64, Math.min(plan.tileSide, plan.width)) * Math.min(plan.tileSide, plan.height)
    let scratch = tilePixels * (plan.channels * 4 + 8)
    let budgetWorkers = cast(u32, ScratchBudget / scratch)
    let workers = Math.min(Math.min(count, budgetWorkers), Math.min(Swag.workerCount(), MaxWorkers))
    let allocator = Swag.getContext().allocator
    let allocatorType: typeinfo = Swag.Allocator
    if pixels < MinParallelPixels or workers < 2 or not allocator or Swag.kindOf(allocator) != allocatorType
    {
        for tile in count
        {
            try encodeTile(output, image, plan, tile % plan.tilesX, tile / plan.tilesX, true)
        }
        return
    }

    const MaxBatch = MaxWorkers * 2
    var chunks: [MaxBatch] ConcatBuffer
    let work = TileWriteWork{image, plan, chunks.buffer}
    let input = &work
    let batch = plan.tileSide <= 512 ? workers * 2 : workers
    var first: u32
    while first < count
    {
        let active = Math.min(batch, count - first)
        var cursor: u32
        let next = &cursor
        var tasks: Swag.TaskGroup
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
                        try encodeTile(&input.chunks[at], input.image, input.plan, tile % width, tile / width)
                    }
                }
            })
        }
        try tasks.join()
        for lane in active
        {
            let chunk = &chunks[lane]
            appendChunks(output, chunk)
            chunk.clear()
        }
        first += active
    }
}

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat => {"JPEG 2000", ".jp2"}

    mtd impl encode(buf: *ConcatBuffer, img: Image, options: any?) fail
    {
        var settings: EncodeOptions
        if options
        {
            if Swag.kindOf(options) != EncodeOptions
            {
                fail BadParameterError{"JPEG 2000 encoder options must be Jp2.EncodeOptions"}
            }
            settings = cast(const *EncodeOptions, options.buffer)[]
        }

        let plan = try makeWritePlan(&img, settings)
        writeJp2Header(buf, &plan)
        writeCodestreamHeader(buf, &plan)
        try encodeTiles(buf, &img, &plan)
        word(buf, 0xFFD9)
    }
}
