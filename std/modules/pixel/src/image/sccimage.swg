#global namespace SccImage

using Core, Core.Serialization

private const DescriptorId  = "a64b6386-3789-42ff-8ae6-55bd23794aae"
private const PixelsId      = "fc4ed28c-9a26-4035-8e97-1091371db860"
private const BlockBytes    = 16_u64 * 1024 * 1024
private const MaxImageBytes = 4_u64 * 1024 * 1024 * 1024

#[TagBinTypeId(DescriptorId), Version(1)]
private struct Descriptor
{
    #[TagBinFieldId(1)]
    width: s32
    #[TagBinFieldId(2)]
    height: s32
    #[TagBinFieldId(3)]
    format: PixelFormat
    #[TagBinFieldId(4)]
    alpha: AlphaMode
    #[TagBinFieldId(5)]
    metadata: Array!{ImageMetadata}
    #[TagBinFieldId(6)]
    blocks: Array!{#type [16] u8}
    #[TagBinFieldId(7)]
    encoding: ColorEncoding     // Absent from files written before images stated it.
}

// Returns the chunk type for a TagBin image descriptor backed by SCC pixel blocks.
public func descriptorType()->Guid128 => expect Guid128.parse(DescriptorId)

// Returns the chunk type and role for a block of packed pixels owned by an image descriptor.
public func pixelType()->Guid128 => expect Guid128.parse(PixelsId)

private func blockId(bytes: [16] u8)->Guid128
{
    var result: Guid128
    result.bytes = bytes
    return result
}

// Writes an image descriptor and its pixel blocks to `writer`, returning the descriptor ID.
//
// `options` selects the descriptor's identity, role, codec and flags. The pixel blocks use the
// same codec and hold at most 16 MiB of decoded bytes each. The image is borrowed for this call.
// Failure can leave some pixel blocks staged in the writer.
public func add(writer: *Scc.Writer, image: *const Image, options: Scc.ChunkOptions)->Guid128 fail
    where ends any ConcatBuffer.firstBucket
    where ends writer
{
    if not image.isValid() or image.byteCount > MaxImageBytes
    {
        fail Errors.InvalidFormatError{"SCC image requires valid packed pixels within the image size limit"}
    }

    var descriptor: Descriptor
    descriptor.width    = image.width
    descriptor.height   = image.height
    descriptor.format   = image.pixelFormat
    descriptor.alpha    = image.alphaMode
    descriptor.metadata = image.metadata
    descriptor.encoding = image.colorEncoding

    let type   = pixelType()
    let bytes  = image.pixels.toSlice()
    var offset = 0_u64
    while offset < bytes.count
    {
        let length = Math.min(BlockBytes, bytes.count - offset)
        let id     = try writer.addChunk(bytes[offset until offset + length],
                                         {typeId: type, roleId: type, codecId: options.codecId, flags: .Required})
        descriptor.blocks.add(id.bytes)
        offset += length
    }

    let encoded = try TagBin.encodeTyped(ref descriptor, #typeof(Descriptor))
    if encoded.count > TagBin.MaxValueBytes
    {
        fail Errors.InvalidFormatError{"SCC image descriptor exceeds the size limit"}
    }

    var info = options
    info.typeId        = descriptorType()
    info.schemaVersion = 1
    return try writer.addChunk(encoded.toSlice(), info)
}

private func readDescriptor(reader: *Scc.Reader, id: Guid128, maxBytes: u64)->struct {descriptor: Descriptor, image: Image} fail
{
    let info = reader.findChunk(id)
    if not info or
       info.typeId != descriptorType() or
       info.schemaVersion != 1 or
       info.storedSize > TagBin.MaxValueBytes or
       info.decodedSize > TagBin.MaxValueBytes
    {
        fail Errors.InvalidFormatError{"SCC image descriptor is missing or invalid"}
    }

    let bytes = try reader.readChunk(id)
    var descriptor: Descriptor
    try TagBin.decodeTyped(bytes.toSlice(), ref descriptor, #typeof(Descriptor))
    if descriptor.width <= 0 or
       descriptor.height <= 0 or
       not descriptor.format.isPacked() or
       (not descriptor.format.hasAlpha() and descriptor.alpha != .Straight) or
       (descriptor.encoding == .Linear and not descriptor.format.isFloat())
    {
        fail Errors.InvalidFormatError{"SCC image descriptor has invalid geometry or pixel format"}
    }

    let rowBytes = cast(u64, descriptor.width) * (descriptor.format.bitsPerPixel() / 8)
    if rowBytes > Swag.S32.Max
    {
        fail Errors.InvalidFormatError{"SCC image row is too large"}
    }

    let byteCount = rowBytes * cast(u64, descriptor.height)
    if byteCount > Math.min(maxBytes, MaxImageBytes) or
       descriptor.blocks.count != (byteCount + BlockBytes - 1) / BlockBytes
    {
        fail Errors.InvalidFormatError{"SCC image block count or dimensions exceed their limits"}
    }

    let type = pixelType()
    var seen: HashTable!{Guid128, bool}
    for block, index in descriptor.blocks
    {
        let id     = blockId(block)
        let info   = reader.findChunk(id)
        let length = Math.min(BlockBytes, byteCount - index * BlockBytes)
        if not info or
           info.typeId != type or
           info.roleId != type or
           info.schemaVersion != 1 or
           info.decodedSize != length or
           info.storedSize > BlockBytes * 2 or
           seen.tryFind(id)
        {
            fail Errors.InvalidFormatError{"SCC image references an invalid pixel block"}
        }

        seen.add(id, true)
    }

    var image = Image.describe(descriptor.width, descriptor.height, descriptor.format, descriptor.alpha)
    image.setColorEncoding(descriptor.encoding)
    return {#move descriptor, #move image}
}

// Reads the image at `id`, checking its geometry and pixel block lengths before allocating.
//
// The result owns its pixels and metadata. The decoded pixels are limited to 4 GiB.
public func read(reader: *Scc.Reader, id: Guid128)->Image fail
    where ends any Array!{UnknownField}
{
    return try read(reader, id, MaxImageBytes)
}

// Reads an SCC image with a caller-provided limit of `maxBytes` for its decoded pixels.
public func read(reader: *Scc.Reader, id: Guid128, maxBytes: u64)->Image fail
    where ends any Array!{UnknownField}
{
    var result = try readDescriptor(reader, id, maxBytes)
    result.image.allocPixels()
    for block, index in result.descriptor.blocks
    {
        let bytes = try reader.readChunk(blockId(block))
        Slice.copy(result.image.pixels.toSlice()[index * BlockBytes until index * BlockBytes + bytes.count], bytes.toSlice())
    }

    result.image.metadata = #move result.descriptor.metadata
    return #move result.image
}

// Copies the descriptor at `id` and its pixel blocks with their existing identities and codecs.
//
// The descriptor is inspected to find its blocks. Pixel bytes are copied in their stored form.
// A failure can leave some of the image's chunks staged in `writer`.
public func copyStored(writer: *Scc.Writer, reader: *Scc.Reader, id: Guid128) fail
    where ends writer
    where ends any Array!{UnknownField}
    where writer apart from reader
{
    let image = try readDescriptor(reader, id, MaxImageBytes)
    for block in image.descriptor.blocks
    {
        let id     = blockId(block)
        let stored = try reader.readStoredChunk(id)
        try writer.addStoredChunk(stored.toSlice(), unwrap reader.findChunk(id))
    }

    let stored = try reader.readStoredChunk(id)
    try writer.addStoredChunk(stored.toSlice(), unwrap reader.findChunk(id))
}
