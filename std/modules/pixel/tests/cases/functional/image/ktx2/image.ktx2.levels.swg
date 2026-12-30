#global #[Swag.StrictSafety]
#global private

using Swag, Core

// Each level of a KTX2 file, decoded from the metadata and its own byte range only, is the image
// and the GPU blocks the whole file gives for that level: BasisLZ, UASTC with Zstandard, and BC7.
#test
{
    for name in ["flighthelmet-rubberwood-basecolor.ktx2", "uastc-leather-normal.ktx2", "bc7-srgb-clipped.ktx2"]
    {
        let file   = expect File.readAllBytes(getTestFixturePath(name))
        let bytes  = file.toSlice()
        let index  = expect Ktx2Levels.indexSize(bytes[0 until Ktx2Levels.HeaderSize])
        let levels = expect Ktx2Levels.parse(bytes[0 until index])
        Swag.require(levels.metadataSize <= bytes.count and levels.levelCount >= 1)
        let metadata = bytes[0 until levels.metadataSize]
        let layout   = expect levels.topDownBlockFormat(metadata)
        var reader   = expect ImageReader.decode(name, bytes)
        Swag.require(reader.info.frames.count == levels.levelCount)

        var previous = Swag.U64.Max
        var topDown = true
        for level in levels.levelCount
        {
            // Levels are stored smallest first.
            let range = levels.range(level)
            Swag.require(range.offset < previous)
            previous = range.offset
            let stored = bytes[range.offset until range.offset + range.size]
            let image  = expect levels.decodeLevel(metadata, level, stored)
            let whole  = expect reader.read(level)
            Swag.require(image.width == whole.width and image.height == whole.height)
            Swag.require(image.pixels.toSlice() == whole.pixels.toSlice())

            var blocks = expect levels.readCompressedLevel(metadata, level, stored, {transcodeTarget: .BC7})
            var wholeOptions: DecodeOptions
            wholeOptions.transcodeTarget = .BC7
            let blockReader = expect ImageReader.decode(name, bytes, wholeOptions)
            let expected    = expect blockReader.readCompressedTexture(level)
            Swag.require(blocks.data().count == expected.data().count)
            Swag.require(blocks.data() == expected.data())
            if layout.available
            {
                Swag.require(layout.format == blocks.format)
            }

            topDown = blocks.turnTopDown() and topDown
        }

        Swag.require(layout.available == topDown)

        // A level does not decode from bytes of the wrong size, or past the level count.
        let first = levels.range(0)
        var shortened: Swag.Error
        catch { discard try levels.decodeLevel(metadata, 0, bytes[first.offset until first.offset + first.size - 1]) } into shortened
        var beyond: Swag.Error
        catch { discard try levels.decodeLevel(metadata, levels.levelCount, bytes[first.offset until first.offset + first.size]) } into beyond
        Swag.require(not shortened.isEmpty() and not beyond.isEmpty())
    }

    // Only one image per level streams.
    let cube = expect File.readAllBytes(getTestFixturePath("imageset-cube.ktx2"))
    requireError(try Ktx2Levels.parse(cube.toSlice()))
}

// A header whose global data or level range ends past the last file offset is refused.
#test
{
    const GlobalRange = 64_u64
    const FirstLevel  = Ktx2Levels.HeaderSize
    for field in [GlobalRange, FirstLevel]
    {
        var file = expect File.readAllBytes(getTestFixturePath("bc7-srgb-clipped.ktx2"))
        Math.writeLittleEndian!{u64}(file.toSlice(), field, Swag.U64.Max - 8)
        Math.writeLittleEndian!{u64}(file.toSlice(), field + 8, 64)

        requireError(try Ktx2Levels.parse(file.toSlice()), Errors.InvalidFormatError)
    }
}
