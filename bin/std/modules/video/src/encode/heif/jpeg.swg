//! Format: HEIF still image with a JPEG primary item.
//! Supported: 8-bit grayscale and opaque RGB/BGR pictures with native sequential or progressive JPEG compression.
//! Role: Packages the native Pixel JPEG encoder's output as one JPEG image item.
#global namespace Heif
#global internal

using Swag, Core, Core.Errors, Pixel

private const EncodeFormat = ImageFormat{"HEIF - JPEG still image", ".heif"}
private const StillImageBrand = boxType("mif1")
private const ImageHandlerId  = boxType("hdlr")
private const PictureTypeId   = boxType("pict")
private const MediaDataId     = boxType("mdat")
private const JpegItem        = 1_u16

// Registers the JPEG-in-HEIF encoder with [[Pixel.Image]] for saving `.heif` files.
//
// Pass [[Pixel.Jpg.EncodeOptions]] to select quality, subsampling, and progressive coding.
// The file stores one JPEG primary item under the `mif1` brand. It accepts Gray8, RGB8,
// BGR8, and fully opaque RGBA8 or BGRA8 input. Call during startup before encoding from
// worker threads. Registration is idempotent.
public func registerImageEncoder()
{
    Image.registerEncoder!{JpegEncoder}()
}

private struct JpegEncoder {}

internal impl IImageEncoder for JpegEncoder
{
    mtd impl format()->ImageFormat => EncodeFormat

    mtd impl encode(buffer: *ConcatBuffer, image: Image, options: any?) fail
    {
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
        try writeJpegHeader(&sink, cast(u32, image.width), cast(u32, image.height), channels, cast(u32, size))
        for bucket in jpeg where bucket.count
        {
            try sink.write(Swag.makeSlice(unwrap bucket.data, bucket.count))
        }

        try sink.close()
    }
}

// Emits the single-item HEIF directory and locates its JPEG payload.
private func writeJpegHeader(sink: *ByteSink, width, height: u32, channels: u8, size: u32) fail
{
    let fileType = try startBox(sink, FileTypeId)
    try sink.writeBigEndian(StillImageBrand)
    try sink.writeBigEndian(0_u32)
    try sink.writeBigEndian(StillImageBrand)
    try finishBox(sink, fileType)

    let meta = try startBox(sink, MetadataId)
    try sink.writeBigEndian(0_u32)     // Full box version and flags.
    try writeJpegItemDirectory(sink)
    try writeJpegItemProperties(sink, width, height, channels)

    let location = try startBox(sink, LocationId)
    try sink.writeBigEndian(0_u32)     // Version 0, absolute extents in this file.
    try sink.writeBigEndian(0x4400_u16) // Four-byte offset and length, no base offset.
    try sink.writeBigEndian(1_u16)     // One located item.
    try sink.writeBigEndian(JpegItem)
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

private func writeJpegItemDirectory(sink: *ByteSink) fail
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
    try sink.writeBigEndian(JpegItem)
    try finishBox(sink, primary)

    let info = try startBox(sink, ItemInfoId)
    try sink.writeBigEndian(0_u32)
    try sink.writeBigEndian(1_u16)     // One item information entry.
    let entry = try startBox(sink, ItemEntryId)
    try sink.writeBigEndian(0x0200_0000_u32) // Version 2 uses 16-bit item IDs.
    try sink.writeBigEndian(JpegItem)
    try sink.writeBigEndian(0_u16)     // No protection.
    try sink.writeBigEndian(JpegId)
    try sink.writeNative(0_u8)         // Empty item name.
    try finishBox(sink, entry)
    try finishBox(sink, info)
}

private func writeJpegItemProperties(sink: *ByteSink, width, height: u32, channels: u8) fail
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
    try finishBox(sink, list)

    let associations = try startBox(sink, AssociationsId)
    try sink.writeBigEndian(0_u32)
    try sink.writeBigEndian(1_u32)     // One item with properties.
    try sink.writeBigEndian(JpegItem)
    try sink.writeNative(2_u8)         // Spatial extents and channel precision.
    try sink.writeNative(0x81_u8)
    try sink.writeNative(0x02_u8)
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
