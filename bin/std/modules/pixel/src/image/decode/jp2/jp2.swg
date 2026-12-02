//! Format: JPEG 2000 Part 1 image decoder.
//! Supported: JP2 and raw J2K, reversible 5/3 and irreversible 9/7, layered LRCP/RLCP/RPCL packets.
//! Role: Reconstructs tiles from Tier-1 coefficients and stores the packed image.
//

#global namespace Jp2

using Core, Core.Errors

internal struct Decoder {}

private struct DecodeCancelledError
{
    using base: Swag.BaseError
}

private func(Sample) reconstructComponent(target: [..] Sample, component: const *PacketComponent,
                                          bounds: Rect, coding: const *Coding) fail
{
    const Orientations: [4] Jp2Tier1.Orientation = [.LL, .HL, .LH, .HH]
    const MaximumBlockArea = 4096
    var buffer: [MaximumBlockArea] s32
    var segments: Array!{Jp2Tier1.Segment}
    let width = bounds.width()
    let height = bounds.height()
    for &res in component.resolutions
    {
        for &band in res.bands
        {
            for &precinct in band.precincts
            {
                for &block in precinct.blocks where block.passes
                {
                    if Swag.isCancelled()
                    {
                        fail DecodeCancelledError{"JPEG 2000 decoding was cancelled"}
                    }

                    let blockWidth  = block.bounds.width()
                    let blockHeight = block.bounds.height()
                    let x = band.offsetX + block.bounds.x0 - band.bounds.x0
                    let y = band.offsetY + block.bounds.y0 - band.bounds.y0
                    if x >= width or y >= height or blockWidth > width - x or blockHeight > height - y or
                       blockWidth * blockHeight > MaximumBlockArea
                    {
                        fail InvalidFormatError{"JPEG 2000 code block is outside its plane"}
                    }

                    segments.count = 0
                    for &segment in block.segments
                    {
                        segments.add({segment.bytes.toSlice(), segment.passes})
                    }

                    let coefficients = buffer[until blockWidth * blockHeight]
                    try Jp2Tier1.decodeBlock(coefficients, blockWidth, blockHeight, Orientations[band.orientation],
                                             block.bitPlanes, coding.style, segments.toSlice())
                    let start = cast(u64, y) * width + x
                    #static if Sample == s32
                    {
                        try storeQuantized53(target[start to], width, coefficients, blockWidth, blockHeight)
                    }
                    else
                    {
                        try storeQuantized97(target[start to], width, coefficients, blockWidth, blockHeight, band.quantization)
                    }
                }
            }
        }
    }

    #static if Sample == s32
    {
        try inverse53(target, width, height, bounds.x0, bounds.y0, coding.levels)
    }
    else
    {
        try inverse97(target, width, height, bounds.x0, bounds.y0, coding.levels)
    }
}

private func(Sample) reconstructTile(image: *Image, stream: const *Stream, part: const *TilePart) fail
{
    let tile = try readTilePackets(stream, part)
    let width  = tile.bounds.width()
    let height = tile.bounds.height()
    let count  = stream.geometry.count
    var samples: [4] Array!{Sample}
    var planes: [4] OutputPlane
    for c in count
    {
        samples[c].resize(cast(u64, width) * height)
        try reconstructComponent!{Sample}(samples[c].toSlice(), &tile.components[c], tile.bounds, &stream.coding)
        planes[c].precision = stream.geometry.precisions[c]
        #static if Sample == s32
        {
            planes[c].samples53 = samples[c].toSlice()
        }
        else
        {
            planes[c].samples97 = samples[c].toSlice()
        }
    }

    let transform: OutputTransform = not stream.coding.multipleComponent ? .None :
                                      (stream.coding.reversible ? .Reversible : .Irreversible)
    let left = tile.bounds.x0 - stream.geometry.canvas.x0
    let top  = tile.bounds.y0 - stream.geometry.canvas.y0
    try writeReconstructedTile(image, planes[until count], transform, left, top, width, height)
}

private func reconstructPart(image: *Image, stream: const *Stream, part: const *TilePart) fail
{
    if stream.coding.reversible
    {
        try reconstructTile!{s32}(image, stream, part)
    }
    else
    {
        try reconstructTile!{f32}(image, stream, part)
    }
}

private func readTileParts(stream: const *Stream)->Array!{TilePart} fail
{
    var input = Cursor{stream.bytes, stream.tilesOffset}
    let count = stream.geometry.tilesX * stream.geometry.tilesY
    var parts: Array!{TilePart}
    parts.resize(count)
    for count
    {
        let part = try readTilePart(&input, stream)
        if not part.data.count or parts[part.index].data.count
        {
            fail InvalidFormatError{"JPEG 2000 tile is duplicated or empty"}
        }

        parts[part.index] = part
    }

    if (try input.marker()) != 0xFFD9 or input.remaining()
    {
        fail InvalidFormatError{"JPEG 2000 codestream end marker is invalid"}
    }

    return #move parts
}

private func reconstructTiles(image: *Image, stream: const *Stream, parts: const [..] TilePart) fail
{
    const MinParallelPixels = 2_000_000_u64
    const MaxWorkers = 4_u64
    const ScratchBudget = 128_u64 * 1024 * 1024

    let canvas = stream.geometry.canvas
    let pixels = cast(u64, canvas.width()) * canvas.height()
    let tilePixels = cast(u64, Math.min(canvas.width(), stream.geometry.tileWidth)) *
                     Math.min(canvas.height(), stream.geometry.tileHeight)
    // Each worker owns the component planes and the wavelet's scratch for one tile at a time.
    let bytesPerTilePixel = stream.geometry.count * 4 + 8
    let budgetWorkers = (ScratchBudget / bytesPerTilePixel) / tilePixels
    let workers = Math.min(Math.min(cast(u64, Swag.workerCount()), MaxWorkers),
                           Math.min(parts.count, budgetWorkers))
    let allocator = Swag.getContext().allocator
    let allocatorType: typeinfo = Swag.Allocator
    if pixels < MinParallelPixels or workers < 2 or not allocator or Swag.kindOf(allocator) != allocatorType
    {
        for &part in parts
        {
            try reconstructPart(image, stream, part)
        }

        return
    }

    // The tiles are disjoint rectangles in the already allocated output.
    var tasks: Swag.TaskGroup
    for lane in workers
    {
        tasks.spawn(func|image, stream, parts, lane, workers, allocator|() fail
        {
            Memory.withAllocator(allocator)
            {
                var index = lane
                while index < parts.count
                {
                    try reconstructPart(image, stream, &parts[index])
                    index += workers
                }
            }
        })
    }

    try tasks.join()
}

internal impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"JPEG 2000", ".jp2;.j2k;.j2c;.jpc"}

    mtd impl decode(bytes: const [..] u8, options: DecodeOptions)->Image fail
    {
        let stream = try readStream(bytes, options)
        let canvas = stream.geometry.canvas
        let width  = canvas.width()
        let height = canvas.height()
        var planes: [4] OutputPlane
        for c in stream.geometry.count
        {
            planes[c].precision = stream.geometry.precisions[c]
        }

        let format = try outputFormat(planes[until stream.geometry.count])
        if width > cast(u32, Swag.S32.Max) / (format.bitsPerPixel() / 8)
        {
            fail UnsupportedFormatError{"JPEG 2000 decoded row is too large"}
        }

        try options.checkImage(cast(s32, width), cast(s32, height), format)
        var image = Image.describe(cast(s32, width), cast(s32, height), format)
        if options.decodeMetadata and stream.icc.count
        {
            var profile: ImageMetadata
            profile.tag = "ICC"
            profile.value.add(stream.icc)
            image.metadata.add(#move profile)
        }

        if not options.decodePixels
        {
            return #move image
        }

        let parts = try readTileParts(&stream)
        image.allocPixels()
        try reconstructTiles(&image, &stream, parts.toSlice())
        return #move image
    }
}
