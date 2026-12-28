//! Format: Khronos Texture 2 decoder.
//! Supported: All mip levels, array layers, cube faces, and depth slices of Vulkan RGB(A), grayscale, 16-bit and float formats;
//!            packed and signed pixels, BC1 through BC7, ETC2, EAC, and two-dimensional ASTC blocks; Basis Universal UASTC LDR blocks
//!            and BasisLZ (ETC1S) textures, decoded to RGBA8; and optional per-level Zstandard or ZLIB
//!            supercompression.
//!            Block extraction supports uncompressed, Zstandard, or ZLIB levels, BC1 RGB/RGBA
//!            variants, sRGB format labels, and DFD alpha association metadata; BasisLZ and UASTC images transcode
//!            to BC7, ASTC 4x4, or ETC2 as `DecodeOptions.transcodeTarget` selects.
//! Not supported: Three-dimensional ASTC blocks, or integer and depth pixel formats.
//! Role: This file validates KTX2 indices and decodes individual texture subresources.
//
#global #[Swag.StrictSafety]
#global namespace Ktx2

using Core, Core.Errors

const Identifier: [12] u8 = [0xAB, 'K', 'T', 'X', ' ', '2', '0', 0xBB, 0x0D, 0x0A, 0x1A, 0x0A]
const HeaderSize = 80_u64

// Data format descriptor color models of the Basis Universal formats, stored with an undefined Vulkan format.
const ColorModelEtc1s = 163_u8
const ColorModelUastc = 166_u8

// Channels of the first UASTC sample that carry alpha: RGBA, luminance and alpha, and red and green
// stored with green in alpha.
const UastcChannelsRgba = 3_u8
const UastcChannelsRrrg = 5_u8
const UastcChannelsRg   = 6_u8

private struct BlockSurface
{
    format: TextureBlocks.Format
    topDown: bool
    footprint: TextureBlocks.Footprint
    offset, length: u64
    inflated: Array!{u8}
}

private struct ParsedLevel
{
    image: Image
    blocks: BlockSurface
    etc1s: Basisu.Etc1sPixels
}

internal struct Decoder
{
    bytes:  maybe [..] const u8
    frames: Array!{ImageFrameInfo}
}

// Footprints of the ASTC formats, in the order of the Vulkan enumerations.
const AstcFootprints: [14] TextureBlocks.Footprint = [{4, 4}, {5, 4}, {5, 5}, {6, 5}, {6, 6}, {8, 5}, {8, 6}, {8, 8}, {10, 5}, {10, 6}, {10, 8}, {10, 10}, {12, 10}, {12, 12}]

// First Vulkan formats of the LDR footprints, which alternate UNORM and sRGB, and of the HDR ones.
const AstcFirstLdr = 157_u32
const AstcFirstHdr = 1000066000_u32

func vkAstcFootprint(vk: u32)->TextureBlocks.Footprint
{
    if vk >= AstcFirstHdr and vk - AstcFirstHdr < AstcFootprints.count
    {
        return AstcFootprints[vk - AstcFirstHdr]
    }

    if vk >= AstcFirstLdr and (vk - AstcFirstLdr) / 2 < AstcFootprints.count
    {
        return AstcFootprints[(vk - AstcFirstLdr) / 2]
    }

    return {}
}

func vkPixelFormat(vk: u32, format: *PixelFormat, blocks: *TextureBlocks.Format, packed: *PackedTexels.Layout)->bool
{
    if vk >= AstcFirstHdr and vk - AstcFirstHdr < AstcFootprints.count
    {
        deref blocks = .AstcHdr
        return true
    }

    if vk > AstcFirstLdr + 1 and (vk - AstcFirstLdr) / 2 < AstcFootprints.count
    {
        deref blocks = .ASTC
        return true
    }

    switch vk
    {
    case 9, 15:  deref format = .Gray8
    case 16, 22: deref format = .GrayAlpha8
    case 23, 29: deref format = .RGB8
    case 30, 36: deref format = .BGR8

    // A8B8G8R8 packed words use RGBA byte order in the little-endian file.
    case 37, 43, 51, 57:     deref format = .RGBA8
    case 44, 50:             deref format = .BGRA8
    case 70:                 deref format = .Gray16
    case 76:                 deref format = .GrayF16
    case 77:                 deref format = .GrayAlpha16
    case 83:                 deref format = .GrayAlphaF16
    case 84:                 deref format = .RGB16
    case 90:                 deref format = .RGBF16
    case 91:                 deref format = .RGBA16
    case 97:                 deref format = .RGBAF16
    case 100:                deref format = .GrayF32
    case 103:                deref format = .GrayAlphaF32
    case 106:                deref format = .RGBF32
    case 109:                deref format = .RGBAF32
    case 131, 132, 133, 134: deref blocks = .BC1
    case 135, 136:           deref blocks = .BC2
    case 137, 138:           deref blocks = .BC3
    case 139:                deref blocks = .BC4
    case 141:                deref blocks = .BC5
    case 143:                deref blocks = .BC6HUnsigned
    case 144:                deref blocks = .BC6HSigned
    case 145, 146:           deref blocks = .BC7
    case 147, 148:           deref blocks = .ETC2RGB
    case 151, 152:           deref blocks = .ETC2RGBA
    case 157, 158:           deref blocks = .ASTC4x4
    case 140:                deref blocks = .BC4Signed
    case 142:                deref blocks = .BC5Signed
    case 149, 150:           deref blocks = .ETC2PunchThrough
    case 153:                deref blocks = .EacR11
    case 154:                deref blocks = .EacR11Signed
    case 155:                deref blocks = .EacRg11
    case 156:                deref blocks = .EacRg11Signed
    case 2:                  deref packed = .R4G4B4A4
    case 3:                  deref packed = .B4G4R4A4High
    case 4:                  deref packed = .B5G6R5
    case 5:                  deref packed = .R5G6B5
    case 6:                  deref packed = .R5G5B5A1
    case 7:                  deref packed = .B5G5R5A1High
    case 8:                  deref packed = .B5G5R5A1
    case 10:                 deref packed = .Signed8
    case 17:                 deref packed = .Signed8x2
    case 24:                 deref packed = .Signed8x3
    case 38, 52:             deref packed = .Signed8x4
    case 58:                 deref packed = .B10G10R10A2
    case 64:                 deref packed = .R10G10B10A2
    case 71:                 deref packed = .Signed16
    case 78:                 deref packed = .Signed16x2
    case 85:                 deref packed = .Signed16x3
    case 92:                 deref packed = .Signed16x4
    case 122:                deref packed = .R11G11B10Float
    case 123:                deref packed = .R9G9B9E5
    default:                 return false
    }

    return true
}

// Four narrow scanlines occupy one vector. Keep a scalar tail for odd heights.
#[Swag.NoInline]
private func flipWordRows(target: [..] u8, source: [..] const u8, rows: u64)
{
    using Math.Simd

    const Reverse = cast(U32x4, [3_u32, 2, 1, 0])
    var loaded: u64
    while rows - loaded >= 4
    {
        Slice.storeAt(target, (rows - loaded - 4) * 4, permute(Slice.loadAt!{U32x4}(source, loaded * 4), Reverse))
        loaded += 4
    }

    for row in loaded until rows
    {
        Slice.storeAt(target, (rows - row - 1) * 4, Slice.loadAt!{u32}(source, row * 4))
    }
}

func copyRows(image: *Image, source: [..] const u8, sourceTopDown: bool) fail
{
    let required = cast(u64, image.rowStride) * cast(u64, image.height)
    if source.count < required
    {
        fail InvalidFormatError{"KTX2 level data is truncated"}
    }

    let pixels = image.pixels.toSlice()
    if not sourceTopDown
    {
        Slice.copy(pixels[0 until required], source[0 until required])
        return
    }

    let stride = cast(u64, image.rowStride)
    if stride == 4 and image.height >= 16
    {
        flipWordRows(pixels, source, cast(u64, image.height))
        return
    }

    for y in image.height
    {
        let targetY = image.height - y - 1
        Slice.copy(pixels[cast(u64, targetY) * stride until cast(u64, targetY + 1) * stride], source[cast(u64, y) * stride until cast(u64, y + 1) * stride])
    }
}

// Reads the vertical direction from the KTX2 key/value section.
func topDown(buffer: [..] const u8, expectedLength: u64)->bool fail
{
    let kvdOffset = Math.readLittleEndian!{u32}(buffer, 56)
    let kvdLength = Math.readLittleEndian!{u32}(buffer, 60)
    var sourceTopDown = true
    if kvdLength
    {
        if cast(u64, kvdOffset) + kvdLength > buffer.count
        {
            fail InvalidFormatError{"KTX2 key/value data exceeds the file"}
        }

        var kvdPosition = cast(u64, kvdOffset)
        let kvdEnd      = kvdPosition + kvdLength
        while kvdPosition < kvdEnd
        {
            if kvdEnd - kvdPosition < 4
            {
                fail InvalidFormatError{"KTX2 key/value length is truncated"}
            }

            let entryLength = cast(u64, Math.readLittleEndian!{u32}(buffer, kvdPosition))
            kvdPosition += 4
            if entryLength > kvdEnd - kvdPosition
            {
                fail InvalidFormatError{"KTX2 key/value entry is truncated"}
            }

            var separator = 0_u64
            while separator < entryLength and buffer[kvdPosition + separator]
            {
                separator += 1
            }

            if separator == entryLength
            {
                fail InvalidFormatError{"KTX2 key/value entry has no key terminator"}
            }

            let key         = cast(string, buffer[kvdPosition until kvdPosition + separator])
            let valueOffset = kvdPosition + separator + 1
            let valueLength = entryLength - separator - 1
            if key == "KTXorientation"
            {
                // KTX strings include a terminating NUL. Older files may omit it.
                let terminated = valueLength == expectedLength + 1 and not buffer[valueOffset + expectedLength]
                if valueLength != expectedLength and not terminated
                {
                    fail InvalidFormatError{"KTX2 orientation length disagrees with the texture dimensions"}
                }

                if expectedLength >= 2
                {
                    let vertical = buffer[valueOffset + 1]
                    if vertical != 'd' and vertical != 'u'
                    {
                        fail InvalidFormatError{"KTX2 orientation has an invalid vertical direction"}
                    }

                    sourceTopDown = vertical == 'd'
                }
            }

            kvdPosition = (kvdPosition + entryLength + 3) & ~3_u64
        }

        if kvdPosition != kvdEnd
        {
            fail InvalidFormatError{"KTX2 key/value padding exceeds its section"}
        }
    }

    return sourceTopDown
}

// Reads the channels of the first sample in a validated UASTC data format descriptor.
func uastcHasAlpha(buffer: [..] const u8, dfdOffset, dfdLength: u32)->bool fail
{
    if dfdLength < 44
    {
        fail InvalidFormatError{"KTX2 UASTC data format descriptor has no sample"}
    }

    let channels = buffer[cast(u64, dfdOffset) + 31] & 0x0F
    return channels == UastcChannelsRgba or channels == UastcChannelsRrrg or channels == UastcChannelsRg
}

impl Decoder
{
    private mtd readImage(buffer: [..] const u8, options: DecodeOptions, levelIndex: u32 = 0, imageIndex: u64 = 0,
                          compressedTarget: maybe *CompressedTextureSource = null, compressedReady: maybe *bool = null,
                          compressedFrame: maybe *const ImageFrameInfo = null, levelData: [..] const u8 = "")->ParsedLevel fail
        where ends compressedTarget.blocks
    {
        if compressedReady
        {
            deref compressedReady = false
        }

        if buffer.count < HeaderSize + 24
        {
            fail InvalidFormatError{"KTX2 header and level index are truncated"}
        }

        for i in Identifier.count where buffer[i] != Identifier[i]
        {
            fail InvalidFormatError{"KTX2 identifier is invalid"}
        }

        let vkFormat   = Math.readLittleEndian!{u32}(buffer, 12)
        let baseWidth  = Math.readLittleEndian!{u32}(buffer, 20)
        let baseHeight = Math.readLittleEndian!{u32}(buffer, 24)
        if levelIndex >= 32
        {
            fail InvalidFormatError{"KTX2 mip level is out of range"}
        }

        let width            = Math.max(baseWidth >> levelIndex, 1_u32)
        let height           = Math.max(baseHeight >> levelIndex, 1_u32)
        let depth            = Math.readLittleEndian!{u32}(buffer, 28)
        let layerCount       = Math.readLittleEndian!{u32}(buffer, 32)
        let faceCount        = Math.readLittleEndian!{u32}(buffer, 36)
        let levelCount       = Math.readLittleEndian!{u32}(buffer, 40)
        let storedLevelCount = Math.max(levelCount, 1_u32)
        let compression      = Math.readLittleEndian!{u32}(buffer, 44)
        let dfdOffset        = Math.readLittleEndian!{u32}(buffer, 48)
        let dfdLength        = Math.readLittleEndian!{u32}(buffer, 52)
        if baseWidth == 0 or baseWidth > cast(u32, Swag.S32.Max) or baseHeight > cast(u32, Swag.S32.Max)
        {
            fail UnsupportedFormatError{"KTX2 dimensions exceed the image limits"}
        }

        if (faceCount != 1 and faceCount != 6) or
           (depth and (faceCount != 1 or not baseHeight)) or
           (faceCount == 6 and baseWidth != baseHeight)
        {
            fail InvalidFormatError{"KTX2 texture dimensions and face count disagree"}
        }

        if storedLevelCount > 32 or levelIndex >= storedLevelCount
        {
            fail InvalidFormatError{"KTX2 mip level is out of range"}
        }

        if cast(u64, storedLevelCount) > (buffer.count - HeaderSize) / 24
        {
            fail InvalidFormatError{"KTX2 level index is truncated"}
        }

        if dfdLength < 28 or
           cast(u64, dfdOffset) + dfdLength > buffer.count or
           Math.readLittleEndian!{u32}(buffer, dfdOffset) != dfdLength
        {
            fail InvalidFormatError{"KTX2 data format descriptor is invalid"}
        }

        if compression > 3
        {
            fail UnsupportedFormatError{"unsupported KTX2 supercompression scheme"}
        }

        let dimensions = baseHeight ? (depth ? 3_u64 : 2_u64) : 1_u64
        let sourceTopDown = try topDown(buffer, dimensions)

        // BasisLZ carries ETC1S codebooks in the global data, so its images decode apart.
        // Its compressed form is a transcode to the blocks the options select.
        if compression == 1
        {
            var result = try Basisu.decodeKtx2(buffer, options, levelIndex, imageIndex, sourceTopDown, compressedTarget, compressedFrame, levelData)
            if compressedTarget and compressedReady
            {
                deref compressedReady = true
            }

            if result.prepared.words.count
            {
                // Only geometry has been decoded. The GPU stage owns the prepared codebook indices.
                var image = result.image
                return {image: #move image, etc1s: #move result.prepared}
            }

            return {image: #move result.image}
        }

        var format    = PixelFormat.RGBA8
        var blocks: TextureBlocks.Format
        var packed: PackedTexels.Layout
        let footprint = vkAstcFootprint(vkFormat)
        if vkFormat == 0
        {
            // Basis Universal stores its formats with an undefined Vulkan format; the descriptor names them.
            let colorModel = buffer[cast(u64, dfdOffset) + 12]
            if colorModel != ColorModelUastc
            {
                fail UnsupportedFormatError{colorModel == ColorModelEtc1s ? "KTX2 ETC1S texture data is not supported" : "KTX2 texture has an undefined Vulkan format and an unsupported color model"}
            }

            blocks = .UASTC
        }
        else if not vkPixelFormat(vkFormat, ref format, ref blocks, ref packed)
        {
            fail UnsupportedFormatError{"KTX2 Vulkan pixel format is not supported"}
        }

        if blocks != .None
        {
            format = TextureBlocks.decodedFormat(blocks)
        }
        else if packed != .None
        {
            format = PackedTexels.decodedFormat(packed)
        }

        let flags     = buffer[cast(u64, dfdOffset) + 15]
        let alphaMode = (flags & 1) != 0 and blocks != .BC4 and blocks != .BC5 and format.hasAlpha() ? AlphaMode.Premultiplied : AlphaMode.Straight

        let decodedWidth  = cast(s32, width)
        let decodedHeight = cast(s32, height)
        try options.checkImage(decodedWidth, decodedHeight, format)
        let rowBytes = cast(u64, width) * cast(u64, format.bitsPerPixel() / 8)
        if rowBytes > cast(u64, Swag.S32.Max)
        {
            fail UnsupportedFormatError{"KTX2 image row exceeds the pixel limits"}
        }

        var result: Image
        result.init(decodedWidth, decodedHeight, format, alphaMode)

        // A descriptor can label float texels as encoded, which leaves their encoding open.
        const TransferLinear = 1_u8
        let transfer = buffer[cast(u64, dfdOffset) + 14]
        if transfer == TransferLinear
        {
            result.setColorEncoding(blocks != .None ? TextureBlocks.colorEncoding(blocks) :
                                    packed != .None ? PackedTexels.colorEncoding(packed) :
                                    format.isFloat() ? .Linear : .Unspecified)
        }

        let levelEntry  = HeaderSize + cast(u64, levelIndex) * 24
        let levelOffset = Math.readLittleEndian!{u64}(buffer, levelEntry)
        let levelLength = Math.readLittleEndian!{u64}(buffer, levelEntry + 8)
        let rawLength   = Math.readLittleEndian!{u64}(buffer, levelEntry + 16)

        // A level read apart, for streaming, comes with the metadata alone in `buffer`.
        if levelData.count and levelData.count != levelLength
        {
            fail InvalidFormatError{"KTX2 level bytes disagree with the level index"}
        }

        if not levelData.count and (levelOffset > buffer.count or levelLength > buffer.count - levelOffset)
        {
            fail InvalidFormatError{"KTX2 base level points outside the file"}
        }

        let imageCount = cast(u64, Math.max(layerCount, 1_u32)) * faceCount * Math.max(depth >> levelIndex, 1_u32)
        if imageCount == 0 or rawLength % imageCount
        {
            fail InvalidFormatError{"KTX2 base level has an invalid layer size"}
        }

        try options.checkFrameCount(imageCount)
        if imageIndex >= imageCount
        {
            fail InvalidFormatError{"KTX2 image index is out of range"}
        }

        var oneImageLength = result.byteCount
        if blocks != .None
        {
            oneImageLength = TextureBlocks.encodedBytes(blocks, width, height, footprint)
        }
        else if packed != .None
        {
            oneImageLength = cast(u64, width) * height * PackedTexels.texelBytes(packed)
        }

        if rawLength / imageCount != oneImageLength
        {
            fail InvalidFormatError{"KTX2 level size disagrees with its image dimensions"}
        }

        if options.maxDecodedBytes and rawLength > options.maxDecodedBytes
        {
            fail UnsupportedFormatError{"KTX2 level exceeds the decoded byte limit"}
        }

        var compressedFormat: CompressedTextureFormat
        let canExtractBlocks     = TextureFile.compressedFormat(blocks, ref compressedFormat)
        let needsCompressedLevel = compressedTarget and
                                   compressedReady and
                                   compressedFrame and
                                   (canExtractBlocks or blocks == .UASTC)
        let needsDecodedLevel = not compressedTarget and options.decodePixels
        let uastcAlpha = blocks == .UASTC and needsCompressedLevel and (try uastcHasAlpha(buffer, dfdOffset, dfdLength))

        let separateLevel = levelData.count != 0
        var inflated: Array!{u8}
        var level         = separateLevel ? levelData : buffer[levelOffset until levelOffset + levelLength]
        if compression and (needsCompressedLevel or needsDecodedLevel)
        {
            if compression == 2
            {
                inflated = #move try Compress.Zstd.decompress(level, rawLength)
            }
            else
            {
                var zlib: Compress.ZLib
                inflated = #move try zlib.decompress(level, rawLength, rawLength)
            }

            if inflated.count != rawLength
            {
                fail InvalidFormatError{"KTX2 compressed level has an invalid decoded size"}
            }

            level = inflated.toSlice()
        }
        else if compression == 0 and levelLength != rawLength
        {
            fail InvalidFormatError{"uncompressed KTX2 level sizes disagree"}
        }

        if compressedTarget and compressedReady and compressedFrame
        {
            // UASTC transcodes to the block format the options select: to BC7, each mode to the
            // BC7 mode that keeps its weights; to ASTC, keeping its decoding exactly; to ETC2, by
            // its ETC hints.
            if blocks == .UASTC
            {
                let imageOffset = imageIndex * oneImageLength
                let source      = level[imageOffset until imageOffset + oneImageLength]
                let count       = oneImageLength / Uastc.BlockBytes
                let isSrgb      = transfer == 2
                var transcoded: Array!{u8}
                switch options.transcodeTarget
                {
                case .BC7:
                    transcoded = try Uastc.transcodeBlocksBc7(source, count)

                case .ASTC4x4:
                    transcoded = try Uastc.transcodeBlocksAstc(source, count)

                case .ETC2:
                    transcoded = try Uastc.transcodeBlocksEtc2(source, count, uastcAlpha)
                }

                let format = transcodedBlockFormat(options.transcodeTarget, uastcAlpha)
                try compressedTarget.initialize(format, deref compressedFrame, isSrgb, uastcAlpha, alphaMode, sourceTopDown, transcoded.toSlice())
                deref compressedReady = true
            }
            else if canExtractBlocks
            {
                let imageOffset = imageIndex * oneImageLength
                let isSrgb      = vkFormat == 132 or
                                  vkFormat == 134 or
                                  vkFormat == 136 or
                                  vkFormat == 138 or
                                  vkFormat == 146 or
                                  vkFormat == 148 or
                                  vkFormat == 152 or
                                  vkFormat == 158
                let hasAlpha = blocks == .BC2 or
                               blocks == .BC3 or
                               blocks == .BC7 or
                               blocks == .ETC2RGBA or
                               blocks == .ASTC4x4 or
                               (blocks == .BC1 and (vkFormat == 133 or vkFormat == 134))
                try compressedTarget.initialize(compressedFormat,
                                                deref compressedFrame,
                                                isSrgb,
                                                hasAlpha,
                                                alphaMode,
                                                sourceTopDown,
                                                level[imageOffset until imageOffset + oneImageLength],
                                                colorEncoding: result.colorEncoding)
                deref compressedReady = true
            }

            return {image: #move result}
        }

        if not options.decodePixels
        {
            return {image: #move result}
        }

        let imageOffset = imageIndex * oneImageLength
        if blocks != .None
        {
            // The temporary inflated level travels with the deferred pixel stage. Without it,
            // offsets refer to the supplied level bytes, or to the complete file.
            let offset = not inflated.count and not separateLevel ? levelOffset + imageOffset : imageOffset
            return {image: #move result, blocks: {blocks, sourceTopDown, footprint, offset, oneImageLength, #move inflated}}
        }

        level = level[imageOffset until imageOffset + oneImageLength]
        result.allocPixels()
        if packed != .None
        {
            PackedTexels.unpack(ref result, level, cast(u64, width) * PackedTexels.texelBytes(packed), packed, sourceTopDown)
        }
        else
        {
            try copyRows(ref result, level, sourceTopDown)
        }

        return {image: #move result}
    }

    mtd decodeImage(buffer: [..] const u8, options: DecodeOptions, levelIndex: u32 = 0, imageIndex: u64 = 0,
                    levelData: [..] const u8 = "")->Image fail
        where waits
    {
        var parsed = try .readImage(buffer, options, levelIndex, imageIndex, levelData: levelData)
        if parsed.etc1s.words.count
        {
            var image = parsed.image
            try Basisu.synthesizeEtc1sHardware(ref image, ref parsed.etc1s)
            return image
        }

        if parsed.blocks.format == .None
        {
            return #move parsed.image
        }

        // Copy the geometry before allocating pixels. The encoded level keeps its own storage.
        var result = parsed.image
        let blocks = ref parsed.blocks
        if options.blockPlacement == .Gpu
        {
            discard try TextureBlocks.checkBlockDecodeGpu(ref result, blocks.length, blocks.format, blocks.footprint)
        }

        let stored = levelData.count ? levelData : buffer
        let level = blocks.inflated.count ? blocks.inflated.toSlice() : stored
        result.allocPixels()
        discard try TextureBlocks.decode(ref result, level[blocks.offset until blocks.offset + blocks.length],
                                         blocks.format, options.blockPlacement, blocks.topDown, blocks.footprint)
        return result
    }

    mtd readCompressedImage(target: *CompressedTextureSource, buffer: [..] const u8, frame: ImageFrameInfo,
                            imageIndex: u64, options: DecodeOptions, levelData: [..] const u8 = "")->bool fail
        where ends target.blocks
    {
        var ready: bool
        discard try .readImage(buffer, options, frame.level, imageIndex, compressedTarget: target,
                               compressedReady: ref ready, compressedFrame: ref frame, levelData: levelData)
        return ready
    }
}

impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"KTX2 - Khronos Texture", ".ktx2"}
    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail => try .decodeImage(buffer, options)
}

impl IImageSetDecoder for Decoder
{
    mtd impl open(buffer: [..] const u8, options: DecodeOptions)->ImageSetInfo fail
        where ends .frames
        where .bytes keeps buffer
    {
        .bytes = buffer
        .frames.clear()
        var probeOptions = options
        probeOptions.decodePixels = false
        discard try .readImage(buffer, probeOptions)
        let levels = Math.max(Math.readLittleEndian!{u32}(buffer, 40), 1_u32)
        let layers = Math.max(Math.readLittleEndian!{u32}(buffer, 32), 1_u32)
        let faces  = Math.readLittleEndian!{u32}(buffer, 36)
        let depth  = Math.readLittleEndian!{u32}(buffer, 28)
        for level in levels
        {
            let probe  = try .readImage(buffer, probeOptions, level)
            let slices = Math.max(depth >> level, 1_u32)
            try options.checkFrameCount(.frames.count + cast(u64, layers) * faces * slices)
            for layer in layers
            {
                for face in faces
                {
                    for slice in slices
                    {
                        let frame: ImageFrameInfo = ImageFrameInfo{kind: .Texture, width: probe.image.width, height: probe.image.height, pixelFormat: probe.image.pixelFormat, level: level, layer: layer, face: face, depthSlice: slice}
                        .frames.add(frame)
                    }
                }
            }
        }

        var result: #returntype
        result.frames = .frames
        return result
    }

    mtd impl readFrame(index: u32, options: DecodeOptions)->Image fail
    {
        if index >= .frames.count
        {
            fail InvalidFormatError{"KTX2 image index is out of range"}
        }

        let frame  = ref .frames[index]
        let buffer = unwrap .bytes
        let faces  = Math.readLittleEndian!{u32}(buffer, 36)
        let slices = Math.max(Math.readLittleEndian!{u32}(buffer, 28) >> frame.level, 1_u32)
        return try .decodeImage(buffer, options, frame.level, (cast(u64, frame.layer) * faces + frame.face) * slices + frame.depthSlice)
    }
}

impl IImageCompressedTextureDecoder for Decoder
{
    mtd impl readCompressed(target: *CompressedTextureSource, buffer: [..] const u8, _: u32, frame: ImageFrameInfo, options: DecodeOptions)->bool fail
        where ends target.blocks
    {
        let faces  = Math.readLittleEndian!{u32}(buffer, 36)
        let slices = Math.max(Math.readLittleEndian!{u32}(buffer, 28) >> frame.level, 1_u32)
        let image  = (cast(u64, frame.layer) * faces + frame.face) * slices + frame.depthSlice
        return try .readCompressedImage(target, buffer, frame, image, options)
    }
}
