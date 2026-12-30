//! Format: ISO BMFF still image with one JPEG, packed uncompressed, or AV1 primary item.
//! Supported: Native JPEG, and 8- or 16-bit grayscale, RGB, and RGBA pixels with optional lossless compression.
//! Role: Serializes the HEIF item directory and writes the primary payload.
#global namespace Heif
#global internal
#global #[Swag.StrictSafety]

using Swag, Core, Core.Errors, Pixel

private const EncodeFormat       = ImageFormat{"HEIF - High Efficiency Image File Format", ".heif"}
private const StillImageBrand    = boxType("mif1")
private const AvifBrand          = boxType("avif")
private const MiafBrand          = boxType("miaf")
private const AvifBaselineBrand  = boxType("MA1B")
private const AvifAdvancedBrand  = boxType("MA1A")
private const Av1ItemId          = boxType("av01")
private const Av1ConfigurationId = boxType("av1C")
private const ImageHandlerId     = boxType("hdlr")
private const PictureTypeId      = boxType("pict")
private const MediaDataId        = boxType("mdat")
private const PrimaryImageItem   = 1_u16

// Selects how an otherwise uncompressed HEIF item is stored.
public enum UncompressedCompressionMode: u8
{
    None        // Stores packed samples directly.
    Deflate     // Wraps packed samples in an RFC 1951 stream.
    Zlib        // Wraps packed samples in an RFC 1950 stream with an Adler-32 checksum.
}

// Selects a primary item with packed grayscale, RGB, or straight RGBA at 8 or 16 bits.
public struct UncompressedEncodeOptions
{
    compression:      UncompressedCompressionMode
    compressionLevel: Compress.Deflate.CompressionLevel = .Default
}

// Registers the HEIF still encoder with [[Pixel.Image]] for saving `.heif` files.
//
// Pass [[Video.Heif.UncompressedEncodeOptions]] to write packed 8- or 16-bit grayscale, RGB, or RGBA samples.
// The uncompressed item can use one lossless Deflate or zlib stream.
// The default stores an opaque JPEG primary item. Pass [[Pixel.Jpg.EncodeOptions]] to
// select JPEG quality, subsampling, and progressive coding. Call during startup before
// encoding from worker threads. Registration is idempotent.
public func registerImageEncoder()
{
    Image.registerEncoder!{Encoder}()
}

private struct EncodedYuvProperties
{
    sampling:  u8
    matrix:    u16
    fullRange: bool
}

// Encodes one top-down 8-bit YCbCr picture as a lossless, uncompressed primary item.
// Supports planar 4:4:4, 4:2:2, and 4:2:0 and keeps the matrix and sample range.
// Pass [[Video.Heif.UncompressedEncodeOptions]] to apply lossless Deflate or zlib compression.
public func encodeUncompressedYuv(planes: *const YuvPlanarView, options: UncompressedEncodeOptions = {})->ConcatBuffer fail
{
    if not planes.isValidLayout()
    {
        fail InvalidFormatError{"HEIF requires valid YCbCr plane dimensions and row strides"}
    }

    let width            = cast(u64, planes.width)
    let height           = cast(u64, planes.height)
    let chromaWidth      = planes.chromaShift ? (width + 1) / 2 : width
    let subsampledHeight = planes.chromaShift != 0 and not planes.fullHeightChroma
    if (planes.chromaShift and (width & 1)) or (subsampledHeight and (height & 1))
    {
        fail UnsupportedFormatError{"HEIF subsampled chroma requires even subsampled dimensions"}
    }

    let chromaHeight = subsampledHeight ? height / 2 : height
    let size         = width * height + 2 * chromaWidth * chromaHeight
    if size > U32.Max - 8
    {
        fail UnsupportedFormatError{"HEIF uncompressed item exceeds the compact box size limit"}
    }

    var matrix: u16
    switch #complete planes.matrix
    {
    case .Bt601:    matrix = 6
    case .Bt709:    matrix = 1
    case .Bt2020:   matrix = 9
    case .Identity: fail UnsupportedFormatError{"HEIF planar items need luma and chroma planes"}
    }

    let color = EncodedYuvProperties{planes.chromaShift == 0 ? 0_u8 : subsampledHeight ? 2_u8 : 1_u8,
                                     matrix, not planes.studioRange}
    var result: ConcatBuffer
    if options.compression != .None
    {
        var input: Array!{u8}
        let samples = input.emplaceInitSlice(size)
        copyUncompressedYuvPlanes(samples, planes, width, height, chromaWidth, chromaHeight)
        try writeCompressedUncompressedSamples(ref result, samples, cast(u32, width), cast(u32, height), 3, 0, 8, ref options, ref color)
        return #move result
    }

    let header       = RawYuvHeaders[color.sampling]
    let target       = writeStoredRawHeader(ref result, ref header, cast(u32, width), cast(u32, height), cast(u32, size))
    let matrixOffset = header.patches.colorMatrix
    target[matrixOffset]     = cast(u8, color.matrix >> 8)
    target[matrixOffset + 1] = cast(u8, color.matrix)
    target[matrixOffset + 2] = color.fullRange ? 128 : 0
    copyUncompressedYuvPlanes(target[header.size until], planes, width, height, chromaWidth, chromaHeight)
    return #move result
}

private func copyUncompressedYuvPlanes(target: [..] u8, planes: *const YuvPlanarView, width, height, chromaWidth, chromaHeight: u64)
{
    let yBytes = width * height
    let cBytes = chromaWidth * chromaHeight
    copyUncompressedYuvPlane(target[until yBytes], planes.luma, planes.lumaStride, width, height)
    copyUncompressedYuvPlane(target[yBytes until yBytes + cBytes], planes.chromaB, planes.chromaStride, chromaWidth, chromaHeight)
    copyUncompressedYuvPlane(target[yBytes + cBytes until], planes.chromaR, planes.chromaStride, chromaWidth, chromaHeight)
}

private func copyUncompressedYuvPlane(output: [..] u8, input: [..] const u8, stride, width, height: u64)
{
    if stride == width
    {
        Slice.copy(output, input[until width * height])
        return
    }

    for row in height
    {
        Slice.copy(output[row * width until (row + 1) * width], input[row * stride until row * stride + width])
    }
}

private struct Encoder {}

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat => EncodeFormat

    mtd impl encode(buffer: *ConcatBuffer, image: Image, options: maybe any) fail
        where ends buffer
    {
        if Swag.kindOf(options) == UncompressedEncodeOptions
        {
            let settings = assume cast(UncompressedEncodeOptions, options)
            try writeUncompressed(buffer, ref image, ref settings)
            return
        }

        if image.pixelFormat == .RGBA8 or image.pixelFormat == .BGRA8
        {
            let rgba = image.pixels.toSlice()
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

        let channels = image.pixelFormat == .Gray8 ? 1_u8 : 3_u8
        try writeHeaderToMemory(buffer, cast(u32, image.width), cast(u32, image.height), channels, cast(u32, size), JpegId)
        for bucket in jpeg where bucket.count
        {
            buffer.addBytes(bucket.bytes(), contiguous: false)
        }
    }
}

private func writeUncompressed(buffer: *ConcatBuffer, image: *const Image, options: *const UncompressedEncodeOptions) fail
{
    var profile: u32
    switch image.pixelFormat
    {
    case .RGB8:  profile = boxType("rgb3")
    case .RGBA8: profile = boxType("rgba")
    case .Gray8, .Gray16, .RGB16, .RGBA16: break
    default:     fail UnsupportedFormatError{"HEIF uncompressed encoding requires 8- or 16-bit grayscale, RGB, or RGBA"}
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

    let depth    = image.pixelFormat.bitDepth()
    let channels = image.bytesPerPixel / (depth / 8)
    let header   = depth == 16 ? (channels == 1 ? RawGray16Header : channels == 4 ? RawRgba16Header : RawRgb16Header) :
                   (channels == 1 ? RawGray8Header : channels == 4 ? RawRgba8Header : RawRgb8Header)
    let bytes = writeStoredRawHeader(buffer, ref header, cast(u32, image.width), cast(u32, image.height), cast(u32, image.byteCount))
    copyUncompressedRows(bytes[header.size until], image, depth)
}

private func writeStoredRawHeader(buffer: *ConcatBuffer, header: *const StoredItemHeader, width, height, size: u32)->[..] u8
    where result from buffer
    where ends buffer.firstBucket
{
    let bytes = buffer.reserveInPlace(header.size + size)
    Slice.copy(bytes[until header.size], header.bytes[until header.size])
    Math.writeBigEndian(bytes, header.patches.dimensions, width)
    Math.writeBigEndian(bytes, header.patches.dimensions + 4, height)
    Math.writeBigEndian(bytes, header.patches.extentSize, size)
    Math.writeBigEndian(bytes, header.patches.mediaSize, size + 8)
    return bytes
}

private func writeCompressedUncompressed(buffer: *ConcatBuffer, image: *const Image, profile: u32, options: *const UncompressedEncodeOptions) fail
{
    let depth    = image.pixelFormat.bitDepth()
    let channels = image.bytesPerPixel / (depth / 8)
    var input: Array!{u8}
    let samples  = input.emplaceInitSlice(image.byteCount)
    copyUncompressedRows(samples, image, depth)
    try writeCompressedUncompressedSamples(buffer,
                                           samples,
                                           cast(u32, image.width),
                                           cast(u32, image.height),
                                           channels,
                                           profile,
                                           depth,
                                           options)
}

private func writeCompressedUncompressedSamples(buffer: *ConcatBuffer, samples: [..] const u8, width, height: u32, channels: u8, profile: u32, depth: u8, options: *const UncompressedEncodeOptions, yuv: maybe *const EncodedYuvProperties = null) fail
{
    var compressed: Array!{u8}
    var method:     u32
    if options.compression == .Deflate
    {
        var encoder: Compress.Deflate
        encoder.init(options.compressionLevel, flags: .Zero)
        try encoder.compress(ref compressed, samples)
        method = boxType("defl")
    }
    else
    {
        var encoder: Compress.ZLib
        compressed = #move try encoder.compress(samples, options.compressionLevel)
        method     = boxType("zlib")
    }

    if compressed.count > U32.Max - 8
    {
        fail UnsupportedFormatError{"HEIF compressed item exceeds the compact box size limit"}
    }

    buffer.grow(compressed.count + 384)
    var sink = ByteSink.createMemory(buffer)
    try writeHeader(ref sink, width, height, channels, cast(u32, compressed.count), UncompressedId, profile, depth, compression: method, yuv: yuv)
    try sink.write(compressed.toSlice())
    try sink.close()
}

private func copyUncompressedRows(target: [..] u8, image: *const Image, depth: u8)
{
    let stride = cast(u64, image.rowStride)
    let height = cast(u64, image.height)
    let source = image.pixels.toSlice()
    for y in height
    {
        let start       = (height - 1 - y) * stride
        let row         = source[start until start + stride]
        let destination = target[y * stride until (y + 1) * stride]
        if not Core.BIG_ENDIAN and depth == 16
        {
            using Math.Simd
            var at = 0_u64
            while at + 16 <= stride
            {
                let samples = Slice.loadAt!{U16x8}(row, at)
                Slice.storeAt(destination, at, Swag.byteSwap(samples))
                at += 16
            }

            while at < stride
            {
                destination[at]     = row[at + 1]
                destination[at + 1] = row[at]
                at += 2
            }
        }
        else
        {
            Slice.copy(destination, row)
        }
    }
}

func writeAvif(buffer: *ConcatBuffer, width, height: u32, level: u8, payload: [..] const u8, color = false, depth = 8_u8) fail
    where ends buffer
{
    var sink     = ByteSink.createMemory(buffer)
    let channels = color ? 3_u8 : 1_u8
    try writeHeader(ref sink, width, height, channels, cast(u32, payload.count), Av1ItemId, depth: depth, av1Level: level)
    try sink.write(payload)
    try sink.close()
}

private struct HeaderPatches
{
    dimensions, extentSize, mediaSize, colorMatrix: u64
}

private struct StoredItemHeader
{
    bytes:   [384] u8
    size:    u64
    patches: HeaderPatches
}

// Generate each fixed uncompressed layout with the normal writer. Only spatial extents
// and payload lengths depend on the input image.
private func buildStoredItemHeader(channels: u8, profile: u32, depth: u8, yuv: maybe *const EncodedYuvProperties = null)->StoredItemHeader
{
    var result: #returntype
    var buffer: ConcatBuffer
    expect writeHeaderToMemory(ref buffer, 0, 0, channels, 0, UncompressedId, profile, depth, patches: ref result.patches, yuv: yuv)
    result.size = buffer.count()
    Swag.assert(result.size <= result.bytes.count)
    var offset = 0_u64
    for bucket in buffer where bucket.count
    {
        Slice.copy(result.bytes[offset until offset + bucket.count], bucket.bytes())
        offset += bucket.count
    }

    return result
}

private const RawGray8Header  = #run buildStoredItemHeader(1, 0, 8)
private const RawGray16Header = #run buildStoredItemHeader(1, 0, 16)
private const RawRgb8Header   = #run buildStoredItemHeader(3, boxType("rgb3"), 8)
private const RawRgba8Header  = #run buildStoredItemHeader(4, boxType("rgba"), 8)
private const RawRgb16Header  = #run buildStoredItemHeader(3, 0, 16)
private const RawRgba16Header = #run buildStoredItemHeader(4, 0, 16)

private func buildStoredYuvHeaders()->[3] StoredItemHeader
{
    var headers: #returntype
    for sampling in headers.count
    {
        let exemplar = EncodedYuvProperties{sampling: cast(u8, sampling)}
        headers[sampling] = buildStoredItemHeader(3, 0, 8, ref exemplar)
    }

    return headers
}

private const RawYuvHeaders = #run buildStoredYuvHeaders()

// Writes the directory and leaves the memory buffer positioned for the payload.
private func writeHeaderToMemory(buffer: *ConcatBuffer, width, height: u32, channels: u8, size, kind: u32, profile = 0_u32, depth = 8_u8, patches: maybe *HeaderPatches = null, yuv: maybe *const EncodedYuvProperties = null) fail
    where ends buffer
{
    var sink = ByteSink.createMemory(buffer)
    try writeHeader(ref sink, width, height, channels, size, kind, profile, depth, patches: patches, yuv: yuv)
    try sink.close()
}

// Emits the single-item HEIF directory and locates its primary payload.
private func writeHeader(sink: *ByteSink, width, height: u32, channels: u8, size, kind: u32, profile = 0_u32, depth = 8_u8, av1Level = 0_u8, compression = 0_u32, patches: maybe *HeaderPatches = null, yuv: maybe *const EncodedYuvProperties = null) fail
{
    let avif     = kind == Av1ItemId
    let explicitComponents = kind == UncompressedId and not profile
    let fileType = try Mp4.beginBox(sink, FileTypeId)
    try sink.writeBigEndian(avif ? AvifBrand : StillImageBrand)
    try sink.writeBigEndian(0_u32)
    try sink.writeBigEndian(StillImageBrand)
    if avif
    {
        try sink.writeBigEndian(AvifBrand)
        try sink.writeBigEndian(MiafBrand)
        try sink.writeBigEndian(channels == 1 ? AvifBaselineBrand : AvifAdvancedBrand)
    }

    try Mp4.endBox(sink, fileType)

    let meta = try Mp4.beginBox(sink, MetadataId)
    try sink.writeBigEndian(0_u32)     // Full box version and flags.
    try writeItemDirectory(sink, kind)
    let dimensions = try writeItemProperties(sink, width, height, channels, profile, depth, avif, av1Level, compression, explicitComponents, yuv, patches)

    let location = try Mp4.beginBox(sink, LocationId)
    try sink.writeBigEndian(0_u32)          // Version 0, absolute extents in this file.
    try sink.writeBigEndian(0x4400_u16)     // Four-byte offset and length, no base offset.
    try sink.writeBigEndian(1_u16)          // One located item.
    try sink.writeBigEndian(PrimaryImageItem)
    try sink.writeBigEndian(0_u16)     // The extent is in the current file.
    try sink.writeBigEndian(1_u16)     // One extent.
    let extent = sink.position()
    try sink.writeBigEndian(0_u32)     // Filled once the directory size is known.
    try sink.writeBigEndian(size)
    try Mp4.endBox(sink, location)
    try Mp4.endBox(sink, meta)

    if patches
    {
        patches.dimensions = dimensions
        patches.extentSize = extent + 4
        patches.mediaSize  = sink.position()
    }

    try sink.writeBigEndian(size + 8)
    try sink.writeBigEndian(MediaDataId)
    try Mp4.patchU32(sink, extent, cast(u32, sink.position()))
}

private func writeItemDirectory(sink: *ByteSink, kind: u32) fail
{
    let handler = try Mp4.beginBox(sink, ImageHandlerId)
    try sink.writeBigEndian(0_u32)     // Version and flags.
    try sink.writeBigEndian(0_u32)     // Predefined field.
    try sink.writeBigEndian(PictureTypeId)
    try sink.writeBigEndian(0_u32)
    try sink.writeBigEndian(0_u32)
    try sink.writeBigEndian(0_u32)
    try sink.writeNative(0_u8)     // Empty handler name.
    try Mp4.endBox(sink, handler)

    let primary = try Mp4.beginBox(sink, PrimaryItemId)
    try sink.writeBigEndian(0_u32)
    try sink.writeBigEndian(PrimaryImageItem)
    try Mp4.endBox(sink, primary)

    let info = try Mp4.beginBox(sink, ItemInfoId)
    try sink.writeBigEndian(0_u32)
    try sink.writeBigEndian(1_u16)     // One item information entry.
    let entry = try Mp4.beginBox(sink, ItemEntryId)
    try sink.writeBigEndian(0x0200_0000_u32)     // Version 2 uses 16-bit item IDs.
    try sink.writeBigEndian(PrimaryImageItem)
    try sink.writeBigEndian(0_u16)     // No protection.
    try sink.writeBigEndian(kind)
    try sink.writeNative(0_u8)     // Empty item name.
    try Mp4.endBox(sink, entry)
    try Mp4.endBox(sink, info)
}

private func writeItemProperties(sink: *ByteSink, width, height: u32, channels: u8, profile: u32, depth: u8, avif: bool, av1Level: u8, compression: u32, explicitComponents: bool, yuv: maybe *const EncodedYuvProperties, patches: maybe *HeaderPatches)->u64 fail
{
    let properties = try Mp4.beginBox(sink, PropertiesId)
    let list       = try Mp4.beginBox(sink, PropertyIdsId)

    let extents = try Mp4.beginBox(sink, ExtentsId)
    try sink.writeBigEndian(0_u32)
    let dimensions = sink.position()
    try sink.writeBigEndian(width)
    try sink.writeBigEndian(height)
    try Mp4.endBox(sink, extents)

    let precision = try Mp4.beginBox(sink, PixelInfoId)
    try sink.writeBigEndian(0_u32)
    try sink.writeNative(channels)
    for _ in channels
    {
        try sink.writeNative(depth)
    }

    try Mp4.endBox(sink, precision)
    if avif
    {
        try writeAv1Properties(sink, av1Level, channels == 3, depth)
    }
    else if explicitComponents
    {
        try writeComponentConfiguration(sink, channels, depth, yuv)
    }
    else if profile
    {
        let config = try Mp4.beginBox(sink, UncompressedConfigId)
        try sink.writeBigEndian(0x01000000_u32)     // Version 1 names the packed profile.
        try sink.writeBigEndian(profile)
        try Mp4.endBox(sink, config)
    }

    if yuv
    {
        let colorBox = try Mp4.beginBox(sink, ColorId)
        try sink.writeBigEndian(NclxId)
        try sink.writeBigEndian(2_u16)     // Color primaries are unspecified.
        try sink.writeBigEndian(2_u16)     // Transfer characteristics are unspecified.
        if patches
        {
            patches.colorMatrix = sink.position()
        }

        try sink.writeBigEndian(yuv.matrix)
        try sink.writeNative(yuv.fullRange ? 128_u8 : 0_u8)
        try Mp4.endBox(sink, colorBox)
    }

    if compression
    {
        let genericCompression = try Mp4.beginBox(sink, ItemCompressionId)
        try sink.writeBigEndian(0_u32)     // Version and flags.
        try sink.writeBigEndian(compression)
        try sink.writeNative(0_u8)     // The entire item is one compressed unit.
        try Mp4.endBox(sink, genericCompression)
    }

    try Mp4.endBox(sink, list)

    let associations = try Mp4.beginBox(sink, AssociationsId)
    try sink.writeBigEndian(0_u32)
    try sink.writeBigEndian(1_u32)     // One item with properties.
    try sink.writeBigEndian(PrimaryImageItem)
    let propertiesCount = yuv ? 5_u8 : (avif or explicitComponents) ? 4_u8 : profile ? 3_u8 : 2_u8
    try sink.writeNative(propertiesCount + cast(u8, compression != 0))
    try sink.writeNative(0x81_u8)     // Spatial extents are essential.
    try sink.writeNative(0x02_u8)     // Channel precision.
    if avif or profile or explicitComponents
    {
        try sink.writeNative(0x83_u8)     // Codec configuration is essential.
    }

    if avif
    {
        try sink.writeNative(0x04_u8)     // Explicit SDR color description.
    }
    else if explicitComponents
    {
        try sink.writeNative(0x84_u8)     // Explicit component definition is essential.
    }

    if yuv
    {
        try sink.writeNative(5_u8)     // CICP matrix and range description.
    }

    if compression
    {
        try sink.writeNative(0x80_u8 | (propertiesCount + 1))
    }

    try Mp4.endBox(sink, associations)
    try Mp4.endBox(sink, properties)
    return dimensions
}

private func writeAv1Properties(sink: *ByteSink, level: u8, color: bool, depth: u8) fail
{
    let config = try Mp4.beginBox(sink, Av1ConfigurationId)
    try sink.writeNative(0x81_u8)     // Configuration record marker and version.
    let profile = color ? 0x20_u8 : depth == 12 ? 0x40_u8 : 0_u8
    try sink.writeNative(profile | level)     // Profile and level index.
    try sink.writeNative(color ? 0x00_u8 : depth == 12 ? 0x7C_u8 : depth == 10 ? 0x5C_u8 : 0x1C_u8)     // Identity RGB8 or monochrome.
    try sink.writeNative(0_u8)     // No initial presentation delay.
    try Mp4.endBox(sink, config)

    let colorBox = try Mp4.beginBox(sink, ColorId)
    try sink.writeBigEndian(NclxId)
    try sink.writeBigEndian(cast(u16, Avif.ColorPrimaries))
    try sink.writeBigEndian(cast(u16, Avif.TransferCharacteristics))
    try sink.writeBigEndian(color ? 0_u16 : cast(u16, Avif.MatrixCoefficients))
    try sink.writeNative(0x80_u8)     // Full sample range.
    try Mp4.endBox(sink, colorBox)
}

private func writeComponentConfiguration(sink: *ByteSink, channels, depth: u8, yuv: maybe *const EncodedYuvProperties) fail
{
    let config = try Mp4.beginBox(sink, UncompressedConfigId)
    try sink.writeBigEndian(0_u32)     // Version 0 describes each component.
    try sink.writeBigEndian(0_u32)     // No compact profile.
    try sink.writeBigEndian(cast(u32, channels))
    for channel in channels
    {
        try sink.writeBigEndian(cast(u16, channel))
        try sink.writeNative(depth - 1)     // Depth minus one.
        try sink.writeBigEndian(0_u16)      // Unsigned samples without extra alignment.
    }

    try sink.writeBigEndian(yuv ? cast(u32, yuv.sampling) << 24 : 0x0001_0000_u32)     // Planar YCbCr or packed color.
    for _ in 5
    {
        try sink.writeBigEndian(0_u32)     // No padding and one tile.
    }

    try Mp4.endBox(sink, config)

    let definitions = try Mp4.beginBox(sink, ComponentDefinitionId)
    try sink.writeBigEndian(cast(u32, channels))
    for channel in channels
    {
        try sink.writeBigEndian(cast(u16, yuv ? 1 + channel : channels == 1 ? 0 : 4 + channel))
    }

    try Mp4.endBox(sink, definitions)
}
