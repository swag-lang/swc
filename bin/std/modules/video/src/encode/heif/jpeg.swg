//! Format: HEIF still image with one JPEG or packed uncompressed primary item.
//! Supported: Native sequential and progressive JPEG, and single-item RGB8 or RGBA8 pixel data.
//! Role: Serializes the HEIF item directory and writes the primary payload.
#global namespace Heif
#global internal

using Swag, Core, Core.Errors, Pixel

private const EncodeFormat = ImageFormat{"HEIF - High Efficiency Image File Format", ".heif"}
private const StillImageBrand = boxType("mif1")
private const ImageHandlerId  = boxType("hdlr")
private const PictureTypeId   = boxType("pict")
private const MediaDataId     = boxType("mdat")
private const PrimaryImageItem        = 1_u16

// Selects an uncompressed primary item with packed RGB8 or straight RGBA8 pixels.
public struct UncompressedEncodeOptions {}

// Registers the HEIF still encoder with [[Pixel.Image]] for saving `.heif` files.
//
// Pass [[Video.Heif.UncompressedEncodeOptions]] to write packed RGB8 or RGBA8 samples.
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
            try writeUncompressed(buffer, &image)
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

private func writeUncompressed(buffer: *ConcatBuffer, image: const *Image) fail
{
    var profile: u32
    switch image.pixelFormat
    {
    case .RGB8:  profile = boxType("rgb3")
    case .RGBA8: profile = boxType("rgba")
    default:
        fail UnsupportedFormatError{"HEIF uncompressed encoding requires RGB8 or RGBA8"}
    }

    if image.byteCount > U32.Max - 8
    {
        fail UnsupportedFormatError{"HEIF uncompressed item exceeds the compact box size limit"}
    }

    // One bucket can transfer directly to Image.encodeToBytes without copying the payload.
    buffer.grow(image.byteCount + 256)
    var sink = ByteSink.createMemory(buffer)
    try writeHeader(&sink, cast(u32, image.width), cast(u32, image.height), image.bytesPerPixel,
                    cast(u32, image.byteCount), UncompressedId, profile)
    let target = unwrap try sink.reserveMemory(image.byteCount)
    let stride = cast(u64, image.rowStride)
    let source = image.pixels.storage()
    for y in cast(u64, image.height)
    {
        Memory.copy(target + y * stride, source + (cast(u64, image.height - 1) - y) * stride, stride)
    }

    try sink.close()
}

// Emits the single-item HEIF directory and locates its primary payload.
private func writeHeader(sink: *ByteSink, width, height: u32, channels: u8, size, kind: u32, profile = 0_u32) fail
{
    let fileType = try startBox(sink, FileTypeId)
    try sink.writeBigEndian(StillImageBrand)
    try sink.writeBigEndian(0_u32)
    try sink.writeBigEndian(StillImageBrand)
    try finishBox(sink, fileType)

    let meta = try startBox(sink, MetadataId)
    try sink.writeBigEndian(0_u32)     // Full box version and flags.
    try writeItemDirectory(sink, kind)
    try writeItemProperties(sink, width, height, channels, profile)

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

private func writeItemProperties(sink: *ByteSink, width, height: u32, channels: u8, profile: u32) fail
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
        try sink.writeNative(8_u8)
    }

    try finishBox(sink, precision)
    if profile
    {
        let config = try startBox(sink, UncompressedConfigId)
        try sink.writeBigEndian(0x01000000_u32) // Version 1 names the packed profile.
        try sink.writeBigEndian(profile)
        try finishBox(sink, config)
    }

    try finishBox(sink, list)

    let associations = try startBox(sink, AssociationsId)
    try sink.writeBigEndian(0_u32)
    try sink.writeBigEndian(1_u32)     // One item with properties.
    try sink.writeBigEndian(PrimaryImageItem)
    try sink.writeNative(profile ? 3_u8 : 2_u8)
    try sink.writeNative(0x81_u8)      // Spatial extents are essential.
    try sink.writeNative(0x02_u8)      // Channel precision.
    if profile
    {
        try sink.writeNative(0x83_u8)  // Uncompressed profile is essential.
    }

    try finishBox(sink, associations)
    try finishBox(sink, properties)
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
