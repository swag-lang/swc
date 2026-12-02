//! Format: ISO BMFF still image with one JPEG, packed uncompressed, or AV1 primary item.
//! Supported: Native JPEG, and 8- or 16-bit RGB and RGBA pixels with optional lossless compression.
//! Role: Serializes the HEIF item directory and writes the primary payload.
#global namespace Heif
#global internal

using Swag, Core, Core.Errors, Pixel

private const EncodeFormat = ImageFormat{"HEIF - High Efficiency Image File Format", ".heif"}
private const StillImageBrand = boxType("mif1")
private const AvifBrand = boxType("avif")
private const MiafBrand = boxType("miaf")
private const AvifBaselineBrand = boxType("MA1B")
private const Av1ItemId = boxType("av01")
private const Av1ConfigurationId = boxType("av1C")
private const ImageHandlerId  = boxType("hdlr")
private const PictureTypeId   = boxType("pict")
private const MediaDataId     = boxType("mdat")
private const PrimaryImageItem        = 1_u16

// Selects how an otherwise uncompressed HEIF item is stored.
public enum UncompressedCompressionMode: u8
{
    None       // Stores packed samples directly.
    Deflate    // Wraps packed samples in an RFC 1951 stream.
    Zlib       // Wraps packed samples in an RFC 1950 stream with an Adler-32 checksum.
}

// Selects a primary item with packed RGB or straight RGBA at 8 or 16 bits.
public struct UncompressedEncodeOptions
{
    compression: UncompressedCompressionMode
    compressionLevel: Compress.Deflate.CompressionLevel = .Default
}

// Registers the HEIF still encoder with [[Pixel.Image]] for saving `.heif` files.
//
// Pass [[Video.Heif.UncompressedEncodeOptions]] to write packed 8- or 16-bit RGB and RGBA samples.
// The uncompressed item can use one lossless Deflate or zlib stream.
// The default stores an opaque JPEG primary item. Pass [[Pixel.Jpg.EncodeOptions]] to
// select JPEG quality, subsampling, and progressive coding. Call during startup before
// encoding from worker threads. Registration is idempotent.
public func registerImageEncoder()
{
    Image.registerEncoder!{Encoder}()
}

private struct Encoder {}

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat => EncodeFormat

    mtd impl encode(buffer: *ConcatBuffer, image: Image, options: any?) fail
    {
        if Swag.kindOf(options) == UncompressedEncodeOptions
        {
            let settings = cast(const *UncompressedEncodeOptions, unwrap options.buffer)
            try writeUncompressed(buffer, &image, settings)
            return
        }

        if image.pixelFormat == .RGBA8 or image.pixelFormat == .BGRA8
        {
            let rgba = image.pixels.storage()
            for index in image.byteCount / 4 where rgba[4 * index + 3] != 255
            {
                fail UnsupportedFormatError{"HEIF JPEG encoding requires opaque pixels"}
            }
        }

        let jpeg = try image.encode("primary.jpg", options)
        let size = jpeg.count()
        if size > U32.Max - 8
        {
            fail UnsupportedFormatError{"HEIF JPEG item exceeds the compact box size limit"}
        }

        var sink = ByteSink.createMemory(buffer)
        let channels = image.pixelFormat == .Gray8 ? 1_u8 : 3_u8
        try writeHeader(&sink, cast(u32, image.width), cast(u32, image.height), channels, cast(u32, size), JpegId)
        for bucket in jpeg where bucket.count
        {
            try sink.write(Swag.makeSlice(unwrap bucket.data, bucket.count))
        }

        try sink.close()
    }
}

private func writeUncompressed(buffer: *ConcatBuffer, image: const *Image, options: const *UncompressedEncodeOptions) fail
{
    var profile: u32
    switch image.pixelFormat
    {
    case .RGB8:  profile = boxType("rgb3")
    case .RGBA8: profile = boxType("rgba")
    case .RGB16, .RGBA16: break
    default:
        fail UnsupportedFormatError{"HEIF uncompressed encoding requires 8- or 16-bit RGB or RGBA"}
    }

    if image.byteCount > U32.Max - 8
    {
        fail UnsupportedFormatError{"HEIF uncompressed item exceeds the compact box size limit"}
    }

    if options.compression != .None
    {
        try writeCompressedUncompressed(buffer, image, profile, options)
        return
    }

    // One bucket can transfer directly to Image.encodeToBytes without copying the payload.
    buffer.grow(image.byteCount + 384)
    var sink = ByteSink.createMemory(buffer)
    let depth = image.pixelFormat.bitDepth()
    let channels = image.bytesPerPixel / (depth / 8)
    try writeHeader(&sink, cast(u32, image.width), cast(u32, image.height), channels,
                    cast(u32, image.byteCount), UncompressedId, profile, depth)
    let target = unwrap try sink.reserveMemory(image.byteCount)
    copyUncompressedRows(target, image, depth)
    try sink.close()
}

private func writeCompressedUncompressed(buffer: *ConcatBuffer, image: const *Image, profile: u32,
                                         options: const *UncompressedEncodeOptions) fail
{
    let depth = image.pixelFormat.bitDepth()
    let channels = image.bytesPerPixel / (depth / 8)
    var input: Array!{u8}
    input.reserve(image.byteCount)
    input.count = image.byteCount
    copyUncompressedRows(input.storage(), image, depth)

    var compressed: Array!{u8}
    var method: u32
    if options.compression == .Deflate
    {
        var encoder: Compress.Deflate
        encoder.init(options.compressionLevel, flags: .Zero)
        try encoder.compress(&compressed, input.toSlice())
        method = boxType("defl")
    }
    else
    {
        var encoder: Compress.ZLib
        compressed = #move try encoder.compress(input.toSlice(), options.compressionLevel)
        method = boxType("zlib")
    }

    if compressed.count > U32.Max - 8
    {
        fail UnsupportedFormatError{"HEIF compressed item exceeds the compact box size limit"}
    }
    buffer.grow(compressed.count + 384)
    var sink = ByteSink.createMemory(buffer)
    try writeHeader(&sink, cast(u32, image.width), cast(u32, image.height), channels,
                    cast(u32, compressed.count), UncompressedId, profile, depth, compression: method)
    try sink.write(compressed.toSlice())
    try sink.close()
}

private func copyUncompressedRows(target: [*] u8, image: const *Image, depth: u8)
{
    let stride = cast(u64, image.rowStride)
    let source = image.pixels.storage()
    for y in cast(u64, image.height)
    {
        let row = source + (cast(u64, image.height - 1) - y) * stride
        let destination = target + y * stride
        if not Core.BIG_ENDIAN and depth == 16
        {
            swapUncompressedWordBytes(destination, row, stride)
        }
        else
        {
            Memory.copy(destination, row, stride)
        }
    }
}

func writeAvif(buffer: *ConcatBuffer, width, height: u32, level: u8, payload: const [..] u8) fail
{
    var sink = ByteSink.createMemory(buffer)
    try writeHeader(&sink, width, height, 1, cast(u32, payload.count), Av1ItemId, av1Level: level)
    try sink.write(payload)
    try sink.close()
}

// Emits the single-item HEIF directory and locates its primary payload.
private func writeHeader(sink: *ByteSink, width, height: u32, channels: u8, size, kind: u32,
                         profile = 0_u32, depth = 8_u8, av1Level = 0_u8, compression = 0_u32) fail
{
    let avif     = kind == Av1ItemId
    let fileType = try startBox(sink, FileTypeId)
    try sink.writeBigEndian(avif ? AvifBrand : StillImageBrand)
    try sink.writeBigEndian(0_u32)
    try sink.writeBigEndian(StillImageBrand)
    if avif
    {
        try sink.writeBigEndian(AvifBrand)
        try sink.writeBigEndian(MiafBrand)
        try sink.writeBigEndian(AvifBaselineBrand)
    }

    try finishBox(sink, fileType)

    let meta = try startBox(sink, MetadataId)
    try sink.writeBigEndian(0_u32)     // Full box version and flags.
    try writeItemDirectory(sink, kind)
    try writeItemProperties(sink, width, height, channels, profile, depth, avif, av1Level, compression)

    let location = try startBox(sink, LocationId)
    try sink.writeBigEndian(0_u32)     // Version 0, absolute extents in this file.
    try sink.writeBigEndian(0x4400_u16) // Four-byte offset and length, no base offset.
    try sink.writeBigEndian(1_u16)     // One located item.
    try sink.writeBigEndian(PrimaryImageItem)
    try sink.writeBigEndian(0_u16)     // The extent is in the current file.
    try sink.writeBigEndian(1_u16)     // One extent.
    let extent = sink.position()
    try sink.writeBigEndian(0_u32)     // Filled once the directory size is known.
    try sink.writeBigEndian(size)
    try finishBox(sink, location)
    try finishBox(sink, meta)

    try sink.writeBigEndian(size + 8)
    try sink.writeBigEndian(MediaDataId)
    try patchWord(sink, extent, cast(u32, sink.position()))
}

private func writeItemDirectory(sink: *ByteSink, kind: u32) fail
{
    let handler = try startBox(sink, ImageHandlerId)
    try sink.writeBigEndian(0_u32)     // Version and flags.
    try sink.writeBigEndian(0_u32)     // Predefined field.
    try sink.writeBigEndian(PictureTypeId)
    try sink.writeBigEndian(0_u32)
    try sink.writeBigEndian(0_u32)
    try sink.writeBigEndian(0_u32)
    try sink.writeNative(0_u8)         // Empty handler name.
    try finishBox(sink, handler)

    let primary = try startBox(sink, PrimaryItemId)
    try sink.writeBigEndian(0_u32)
    try sink.writeBigEndian(PrimaryImageItem)
    try finishBox(sink, primary)

    let info = try startBox(sink, ItemInfoId)
    try sink.writeBigEndian(0_u32)
    try sink.writeBigEndian(1_u16)     // One item information entry.
    let entry = try startBox(sink, ItemEntryId)
    try sink.writeBigEndian(0x0200_0000_u32) // Version 2 uses 16-bit item IDs.
    try sink.writeBigEndian(PrimaryImageItem)
    try sink.writeBigEndian(0_u16)     // No protection.
    try sink.writeBigEndian(kind)
    try sink.writeNative(0_u8)         // Empty item name.
    try finishBox(sink, entry)
    try finishBox(sink, info)
}

private func writeItemProperties(sink: *ByteSink, width, height: u32, channels: u8, profile: u32, depth: u8,
                                 avif: bool, av1Level: u8, compression: u32) fail
{
    let properties = try startBox(sink, PropertiesId)
    let list = try startBox(sink, PropertyIdsId)

    let extents = try startBox(sink, ExtentsId)
    try sink.writeBigEndian(0_u32)
    try sink.writeBigEndian(width)
    try sink.writeBigEndian(height)
    try finishBox(sink, extents)

    let precision = try startBox(sink, PixelInfoId)
    try sink.writeBigEndian(0_u32)
    try sink.writeNative(channels)
    for channels
    {
        try sink.writeNative(depth)
    }

    try finishBox(sink, precision)
    if avif
    {
        try writeAv1Properties(sink, av1Level)
    }
    else if depth == 16
    {
        try writeWordConfiguration(sink, channels)
    }
    else if profile
    {
        let config = try startBox(sink, UncompressedConfigId)
        try sink.writeBigEndian(0x01000000_u32) // Version 1 names the packed profile.
        try sink.writeBigEndian(profile)
        try finishBox(sink, config)
    }

    if compression
    {
        let genericCompression = try startBox(sink, ItemCompressionId)
        try sink.writeBigEndian(0_u32) // Version and flags.
        try sink.writeBigEndian(compression)
        try sink.writeNative(0_u8) // The entire item is one compressed unit.
        try finishBox(sink, genericCompression)
    }

    try finishBox(sink, list)

    let associations = try startBox(sink, AssociationsId)
    try sink.writeBigEndian(0_u32)
    try sink.writeBigEndian(1_u32)     // One item with properties.
    try sink.writeBigEndian(PrimaryImageItem)
    let propertiesCount = avif or depth == 16 ? 4_u8 : profile ? 3_u8 : 2_u8
    try sink.writeNative(propertiesCount + cast(u8, compression != 0))
    try sink.writeNative(0x81_u8)      // Spatial extents are essential.
    try sink.writeNative(0x02_u8)      // Channel precision.
    if avif or profile or depth == 16
    {
        try sink.writeNative(0x83_u8)  // Codec configuration is essential.
    }
    if avif
    {
        try sink.writeNative(0x04_u8)  // Explicit SDR color description.
    }
    else if depth == 16
    {
        try sink.writeNative(0x84_u8)  // Explicit component definition is essential.
    }

    if compression
    {
        try sink.writeNative(0x80_u8 | (propertiesCount + 1))
    }

    try finishBox(sink, associations)
    try finishBox(sink, properties)
}

private func writeAv1Properties(sink: *ByteSink, level: u8) fail
{
    let config = try startBox(sink, Av1ConfigurationId)
    try sink.writeNative(0x81_u8) // Configuration record marker and version.
    try sink.writeNative(level)   // Main profile and the sequence header's level index.
    try sink.writeNative(0x1C_u8) // Main tier, 8-bit, monochrome and 4:2:0 sampling flags.
    try sink.writeNative(0_u8)    // No initial presentation delay.
    try finishBox(sink, config)

    let color = try startBox(sink, ColorId)
    try sink.writeBigEndian(NclxId)
    try sink.writeBigEndian(cast(u16, Avif.ColorPrimaries))
    try sink.writeBigEndian(cast(u16, Avif.TransferCharacteristics))
    try sink.writeBigEndian(cast(u16, Avif.MatrixCoefficients))
    try sink.writeNative(0x80_u8) // Full sample range.
    try finishBox(sink, color)
}

private func writeWordConfiguration(sink: *ByteSink, channels: u8) fail
{
    let config = try startBox(sink, UncompressedConfigId)
    try sink.writeBigEndian(0_u32)  // Version 0 describes each component.
    try sink.writeBigEndian(0_u32)  // No compact profile.
    try sink.writeBigEndian(cast(u32, channels))
    for channel in channels
    {
        try sink.writeBigEndian(cast(u16, channel))
        try sink.writeNative(15_u8)  // Depth minus one.
        try sink.writeBigEndian(0_u16) // Unsigned samples without extra alignment.
    }
    try sink.writeBigEndian(0x0001_0000_u32) // Pixel interleave, no subsampling, big endian.
    for 5
    {
        try sink.writeBigEndian(0_u32) // No padding and one tile.
    }
    try finishBox(sink, config)

    let definitions = try startBox(sink, ComponentDefinitionId)
    try sink.writeBigEndian(cast(u32, channels))
    for channel in channels
    {
        try sink.writeBigEndian(cast(u16, 4 + channel)) // Red, green, blue, optional alpha.
    }
    try finishBox(sink, definitions)
}

private func startBox(sink: *ByteSink, kind: u32)->u64 fail
{
    let start = sink.position()
    try sink.writeBigEndian(0_u32)
    try sink.writeBigEndian(kind)
    return start
}

private func finishBox(sink: *ByteSink, start: u64) fail
{
    try patchWord(sink, start, cast(u32, sink.position() - start))
}

private func patchWord(sink: *ByteSink, offset: u64, value: u32) fail
{
    let stored = Math.nativeToBigEndian(value)
    try sink.patch(offset, Swag.makeSlice(cast(const [*] u8, &stored), #sizeof(u32)))
}
