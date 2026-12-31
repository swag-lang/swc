#global #[Swag.StrictSafety]

#global private

using Core

struct Chunk
{
    type: String
    data: Array!{u8}
}

func readChunks(file: [..] const u8)->Array!{Chunk}
{
    var result: #returntype
    var offset = 8_u64
    while offset < file.count
    {
        let length = cast(u64, Math.readBigEndian!{u32}(file, offset))
        var chunk: Chunk
        chunk.type = cast(string, file[offset + 4 until offset + 8])
        chunk.data.add(file[offset + 8 until offset + 8 + length])
        result.add(#move chunk)
        offset += length + 12
    }

    return result
}

func writeChunks(chunks: Array!{Chunk})->Array!{u8}
{
    var result: #returntype
    result.add([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    for chunk in chunks
    {
        result.addBigEndian(cast(u32, chunk.data.count))
        let start = result.count
        result.add(cast([..] const u8, chunk.type.toString()))
        result.add(chunk.data.toSlice())
        result.addBigEndian(Hash.Crc32.compute(result.toSlice()[start to]))
    }

    return result
}

func findChunk(chunks: Array!{Chunk}, type: string, skip = 0_u64)->u64
{
    var remaining = skip
    for chunk, index in chunks where chunk.type.toString() == type
    {
        if not remaining
        {
            return index
        }

        remaining -= 1
    }

    Swag.panic("the fixture has no such chunk", #curlocation)
}

// The default picture remains, and the reader tells it apart from a file without animation.
func requireStillPicture(file: [..] const u8, expected: Image)
{
    var reader = expect ImageReader.decode("damaged.apng", file)
    Swag.require(reader.info.isAnimationDropped)
    Swag.require(reader.info.frames.count == 1 and reader.info.frames[0].kind == .Still)
    let frame = expect reader.read(0)
    let image = expect Image.decode("damaged.apng", file)
    Swag.require(Slice.equals(frame.pixels.toSlice(), expected.pixels.toSlice()))
    Swag.require(Slice.equals(image.pixels.toSlice(), expected.pixels.toSlice()))
}

#test
{
    let source   = loadFixtureBytes("imageset-animation.apng")
    let expected = expect Image.decode("source.apng", source.toSlice())
    let intact   = expect ImageReader.decode("source.apng", source.toSlice())
    let frames   = cast(u8, intact.info.frames.count)
    Swag.require(frames > 1 and not intact.info.isAnimationDropped)

    // A frame count that is zero, too low, or too high, up to one no reader could index.
    for count in [0_u8, frames - 1, frames + 1, 255]
    {
        var chunks = readChunks(source.toSlice())
        let index  = findChunk(chunks, "acTL")
        let data   = chunks[index].data.toSlice()
        data[0] = count == 255 ? 255 : 0
        data[3] = count
        let file = writeChunks(chunks)
        requireStillPicture(file.toSlice(), expected)
    }

    // A missing chunk of each type.
    for type in ["acTL", "fcTL", "fdAT"]
    {
        var chunks = readChunks(source.toSlice())
        chunks.removeAtOrdered(findChunk(chunks, type))
        let file = writeChunks(chunks)
        requireStillPicture(file.toSlice(), expected)
    }

    // A sequence number that leaves a gap, and a frame that reaches outside the canvas.
    for type in ["fcTL", "fdAT"]
    {
        var chunks = readChunks(source.toSlice())
        let index  = findChunk(chunks, type)
        chunks[index].data[3] += 5
        let file = writeChunks(chunks)
        requireStillPicture(file.toSlice(), expected)
    }

    scope
    {
        var chunks = readChunks(source.toSlice())
        let index  = findChunk(chunks, "fcTL", 1)
        chunks[index].data[12] = 1
        let file = writeChunks(chunks)
        requireStillPicture(file.toSlice(), expected)
    }
}

// A wrong checksum drops the animation, but still refuses the picture itself.
#test
{
    let source   = loadFixtureBytes("imageset-animation.apng")
    let expected = expect Image.decode("source.apng", source.toSlice())
    for type in ["fdAT", "IDAT"]
    {
        var file  = source
        var start = 0_u64
        while not Slice.equals(file.toSlice()[start until start + 4], cast([..] const u8, type))
        {
            start += 1
        }

        file[start + 8] ^= 1
        if type == "fdAT"
        {
            requireStillPicture(file.toSlice(), expected)
        }
        else
        {
            requireError(try Image.decode("damaged.apng", file.toSlice()), Errors.InvalidFormatError)
            requireError(try ImageReader.decode("damaged.apng", file.toSlice()), Errors.InvalidFormatError)
        }
    }
}
