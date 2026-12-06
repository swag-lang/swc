#global if #command == Swag.CompilerCommand.Test
#global private

using Core

#test
{
    let temp       = Env.getSpecialDirectory(.Temp)
    let path       = Path.combine(temp, Format.toString("pixel-scc-%.scc", Guid64.random()))
    let incomplete = Path.combine(temp, Format.toString("pixel-scc-%.scc", Guid64.random()))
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

    var reader: Scc.Reader
    expect reader.initialize(path)
    let restored = expect SccImage.read(ref reader, id)
    Swag.require(restored.pixelFormat == image.pixelFormat and restored.alphaMode == image.alphaMode)
    Swag.require(Slice.equals(restored.pixels.toSlice(), image.pixels.toSlice()))
    Swag.require(restored.metadata.count == 1 and restored.metadata[0].opCompare(image.metadata[0]) == 0)

    var error: Swag.Error
    discard catch SccImage.read(ref reader, id, maxBytes: 15) into error
    Swag.require(error.value() is Errors.InvalidFormatError)

    writer.initialize(kind)
    let descriptor = expect reader.readStoredChunk(id)
    expect writer.addStoredChunk(descriptor.toSlice(), unwrap reader.findChunk(id))
    expect writer.saveAtomic(incomplete)
    reader.close()
    expect reader.initialize(incomplete)
    discard catch SccImage.read(ref reader, id) into error
    Swag.require(error.value() is Errors.InvalidFormatError)
}
