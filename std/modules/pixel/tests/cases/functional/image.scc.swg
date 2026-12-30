#global #[Swag.StrictSafety]

#global private

using Core

func expectSccImage(path: string, id: Guid128)->Image
{
    var reader: Scc.Reader
    expect reader.initialize(path)
    return expect SccImage.read(ref reader, id)
}

func requireSccByteLimit(path: string, id: Guid128)
{
    var reader: Scc.Reader
    expect reader.initialize(path)
    requireError(try SccImage.read(ref reader, id, maxBytes: 15), Errors.InvalidFormatError)
}

#test
{
    let path       = makeTempImagePath(".scc", prefix: "pixel-scc-")
    let incomplete = makeTempImagePath(".scc", prefix: "pixel-scc-")
    defer discard catch File.delete(path)
    defer discard catch File.delete(incomplete)

    var image = Image.create(2, 2, .BGRA8, alphaMode: .Premultiplied)
    image.fill(Color.fromRgb(0, 255, 0))
    var metadata = ImageMetadata{signature: 13}
    metadata.value.add(42)
    image.metadata.add(#move metadata)

    let kind = Guid128.random()
    var writer: Scc.Writer
    writer.initialize(kind)
    let id = expect SccImage.add(ref writer, ref image, {codecId: Scc.deflateCodecId()})
    expect writer.saveAtomic(path)

    writer.initialize(kind)
    var reader: Scc.Reader
    expect reader.initialize(path)
    let descriptor = expect reader.readStoredChunk(id)
    expect writer.addStoredChunk(descriptor.toSlice(), unwrap reader.findChunk(id))
    expect writer.saveAtomic(incomplete)
    reader.close()
    expect reader.initialize(incomplete)
    requireError(try SccImage.read(ref reader, id), Errors.InvalidFormatError)

    let restored = expectSccImage(path, id)
    Swag.require(restored.pixelFormat == image.pixelFormat and restored.alphaMode == image.alphaMode)
    Swag.require(Slice.equals(restored.pixels.toSlice(), image.pixels.toSlice()))
    Swag.require(restored.metadata.count == 1 and restored.metadata[0].opCompare(image.metadata[0]) == 0)
    requireSccByteLimit(path, id)
}

// The pixels of a large image take several blocks, and the last one is shorter.
#test
{
    var image = Image.create(4096, 1030, .BGRA8)
    for index in image.pixels.count
    {
        image.pixels[index] = cast(u8, (index * 7 + index / 65_536) & 0xFF)
    }

    let kind = Guid128.random()
    var writer: Scc.Writer
    writer.initialize(kind)
    let id   = expect SccImage.add(ref writer, ref image, {codecId: Scc.deflateCodecId()})
    let path = makeTempImagePath(".scc", prefix: "pixel-scc-")
    defer discard catch File.delete(path)
    expect writer.saveAtomic(path)

    var reader: Scc.Reader
    expect reader.initialize(path)
    let restored = expect SccImage.read(ref reader, id)
    Swag.require(Slice.equals(restored.pixels.toSlice(), image.pixels.toSlice()))
}
