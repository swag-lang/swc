#global #[Swag.StrictSafety]

//! Format: BasisLZ supercompression of KTX2 textures.
//! Supported: ETC1S images of every level, layer and face, with or without an alpha slice.
//! Not supported: 3D textures and video P-frames.
//! Role: This file reads the BasisLZ global data of a KTX2 file and decodes one image of it.
//
// @LICENCE: Apache-2.0
// @ORIGIN: KTX 2.0 specification, BasisLZ global data, https://registry.khronos.org/KTX/specs/2.0/ktxspec.v2.html
// @NOTICE: /THIRDPARTY.md#basis-universal

#global namespace Basisu

using Core, Core.Errors

const GlobalHeaderSize = 20_u64
const ImageDescSize    = 20_u64

// Where the compressed data of one ETC1S image lies inside its level.
struct Etc1sImageDesc
{
    rgbOffset:   u32
    rgbLength:   u32
    alphaOffset: u32
    alphaLength: u32
}

// The parsed global data of a BasisLZ texture.
struct BasisLz
{
    codebook: Etc1sCodebook
    images:   Array!{Etc1sImageDesc}
    hasAlpha: bool
}

private struct Etc1sSlices
{
    color, alpha: Array!{Etc1sBlock}
}

struct Etc1sImage
{
    image: Image
    prepared: Etc1sPixels
}

impl BasisLz
{
    // Parses the KTX2 supercompression global data. `imageCount` counts the images of every level.
    func parse(file: [..] const u8, imageCount: u64, hasAlpha: bool)->BasisLz fail
    {
        let offset = Math.readLittleEndian!{u64}(file, 64)
        let length = Math.readLittleEndian!{u64}(file, 72)
        if offset > file.count or length > file.count - offset or length < GlobalHeaderSize
        {
            fail InvalidFormatError{"BasisLZ global data lies outside the file"}
        }

        let globalData      = file[offset until offset + length]
        let endpointCount   = cast(u32, Math.readLittleEndian!{u16}(globalData, 0))
        let selectorCount   = cast(u32, Math.readLittleEndian!{u16}(globalData, 2))
        let endpointsLength = cast(u64, Math.readLittleEndian!{u32}(globalData, 4))
        let selectorsLength = cast(u64, Math.readLittleEndian!{u32}(globalData, 8))
        let tablesLength    = cast(u64, Math.readLittleEndian!{u32}(globalData, 12))
        let extendedLength  = cast(u64, Math.readLittleEndian!{u32}(globalData, 16))
        if imageCount > (length - GlobalHeaderSize) / ImageDescSize
        {
            fail InvalidFormatError{"BasisLZ image descriptors are truncated"}
        }

        let descEnd = GlobalHeaderSize + imageCount * ImageDescSize
        if endpointsLength + selectorsLength + tablesLength + extendedLength > length - descEnd
        {
            fail InvalidFormatError{"BasisLZ codebooks are truncated"}
        }

        if not endpointsLength or not selectorsLength or not tablesLength
        {
            fail InvalidFormatError{"BasisLZ codebooks are empty"}
        }

        var result: #returntype
        result.hasAlpha = hasAlpha
        result.images.resize(imageCount)
        for ref image, index in result.images
        {
            // The first word holds the image flags; a P-frame only exists in video textures.
            let desc = globalData[GlobalHeaderSize + index * ImageDescSize to]
            if Math.readLittleEndian!{u32}(desc, 0) & 2
            {
                fail UnsupportedFormatError{"BasisLZ video P-frames are not supported"}
            }

            image.rgbOffset   = Math.readLittleEndian!{u32}(desc, 4)
            image.rgbLength   = Math.readLittleEndian!{u32}(desc, 8)
            image.alphaOffset = Math.readLittleEndian!{u32}(desc, 12)
            image.alphaLength = Math.readLittleEndian!{u32}(desc, 16)
            if not image.rgbLength or (hasAlpha and not image.alphaLength)
            {
                fail InvalidFormatError{"BasisLZ image has no slice"}
            }
        }

        let endpointsStart = descEnd
        let selectorsStart = endpointsStart + endpointsLength
        let tablesStart    = selectorsStart + selectorsLength
        result.codebook = try Etc1sCodebook.decode(endpointCount,
                                                   selectorCount,
                                                   globalData[endpointsStart until selectorsStart],
                                                   globalData[selectorsStart until tablesStart],
                                                   globalData[tablesStart until tablesStart + tablesLength])
        return result
    }

    private mtd decodeImageBlocks(level: [..] const u8, descIndex: u64, blocksX, blocksY: u32)->Etc1sSlices fail
    {
        let desc = .images[descIndex]
        var result: #returntype
        result.color = try .codebook.decodeSlice(try slice(level, desc.rgbOffset, desc.rgbLength), blocksX, blocksY)
        if .hasAlpha
        {
            result.alpha = try .codebook.decodeSlice(try slice(level, desc.alphaOffset, desc.alphaLength), blocksX, blocksY)
        }

        return result
    }

    // Decodes image `descIndex`, stored in `level`, into an allocated RGBA8 image.
    mtd decodeImage(image: *Image, level: [..] const u8, descIndex: u64, sourceTopDown: bool) fail
    {
        let blocksX = (cast(u32, image.width) + 3) / 4
        let blocksY = (cast(u32, image.height) + 3) / 4
        let blocks = try .decodeImageBlocks(level, descIndex, blocksX, blocksY)
        .codebook.writeColor(image, blocks.color.toSlice(), blocksX, sourceTopDown)
        if .hasAlpha
        {
            .codebook.writeAlpha(image, blocks.alpha.toSlice(), blocksX, sourceTopDown)
        }
    }

    // Reuses the native palettes and selectors. Keeping separate alpha indices
    // preserves all levels of the alpha slice, including levels EAC would approximate.
    mtd prepareImage(level: [..] const u8, descIndex: u64, width, height: u32, topDown: bool)->Etc1sPixels fail
    {
        let blocksX = (width + 3) / 4
        let blocksY = (height + 3) / 4
        let paletteWords = .codebook.palettes.count * 4
        let colors = paletteWords + .codebook.selectors.count
        let blocks = cast(u64, blocksX) * blocksY
        let alpha = .hasAlpha ? colors + blocks : 0_u64
        let total = colors + blocks * (.hasAlpha ? 2_u64 : 1_u64)
        if cast(u64, width) * height * 4 > ImageMapStorageBytes or total > ImageMapStorageBytes / #sizeof(u32)
        {
            fail ImageProcessingError{"ETC1S pixel synthesis exceeds the GPU storage limit"}
        }

        let decoded = try .decodeImageBlocks(level, descIndex, blocksX, blocksY)
        var result = Etc1sPixels{selectorAt: cast(u32, paletteWords), colorAt: cast(u32, colors),
                                 alphaAt: cast(u32, alpha), topDown: topDown}
        result.words.resize(total)
        let words = result.words.toSlice()
        Slice.copy(Slice.asMutableBytes(words[until paletteWords]), Slice.asBytes(.codebook.palettes.toSlice()))
        Slice.copy(words[paletteWords until colors], .codebook.selectors.toSlice())
        for block, index in decoded.color
        {
            words[colors + index] = cast(u32, block.endpoint) | (cast(u32, block.selector) << 16)
        }

        for block, index in decoded.alpha
        {
            words[alpha + index] = cast(u32, block.endpoint) | (cast(u32, block.selector) << 16)
        }

        return result
    }
}

impl BasisLz
{
    // Transcodes image `descIndex`, stored in `level`, to blocks of `target` in raster order.
    mtd transcode(level: [..] const u8, descIndex: u64, width, height: u32, target: CompressedTextureTarget)->Array!{u8} fail
    {
        let blocksX = (width + 3) / 4
        let blocksY = (height + 3) / 4
        let slices = try .decodeImageBlocks(level, descIndex, blocksX, blocksY)
        let color = slices.color.toSlice()
        let alpha = slices.alpha.toSlice()
        switch target
        {
        case .BC7:     return .codebook.transcodeBc7(color, alpha)
        case .ASTC4x4: return .codebook.transcodeAstc(color, alpha)
        case .ETC2:    return .codebook.transcodeEtc2(color, alpha)
        }
    }
}

private func slice(level: [..] const u8, offset, length: u32)->[..] const u8 fail
{
    if cast(u64, offset) + length > level.count
    {
        fail InvalidFormatError{"BasisLZ slice lies outside its level"}
    }

    return level[offset until cast(u64, offset) + length]
}

// True when the data format descriptor of a BasisLZ texture declares a second, alpha, sample.
func hasAlphaSample(file: [..] const u8, dfdOffset, dfdLength: u32)->bool fail
{
    // The descriptor starts with its total size, then the basic block header of 24 bytes.
    if dfdLength < 28 + 16
    {
        fail InvalidFormatError{"BasisLZ data format descriptor has no sample"}
    }

    let block     = file[cast(u64, dfdOffset) + 4 to]
    let blockSize = cast(u32, Math.readLittleEndian!{u16}(block, 6))
    if blockSize < 24 + 16 or blockSize > dfdLength - 4 or (blockSize - 24) % 16
    {
        fail InvalidFormatError{"BasisLZ data format descriptor is invalid"}
    }

    let samples = (blockSize - 24) / 16
    return samples >= 2 and (block[24 + 16 + 3] & 0x0F) == 15
}

// Decodes one image of a BasisLZ KTX2 texture. The KTX2 decoder has validated the header,
// the descriptor and the key/value data; this reads the level index and the global data.
// With a compressed target, the image is transcoded there instead, to the blocks the options select.
func decodeKtx2(file: [..] const u8,
                options: DecodeOptions,
                levelIndex: u32,
                imageIndex: u64,
                sourceTopDown: bool,
                compressedTarget: maybe *CompressedTextureSource = null,
                compressedFrame: maybe *const ImageFrameInfo = null,
                levelData: [..] const u8 = "")->Etc1sImage fail
    where ends compressedTarget.blocks
{
    let vkFormat   = Math.readLittleEndian!{u32}(file, 12)
    let baseWidth  = Math.readLittleEndian!{u32}(file, 20)
    let baseHeight = Math.readLittleEndian!{u32}(file, 24)
    let depth      = Math.readLittleEndian!{u32}(file, 28)
    let layers     = cast(u64, Math.max(Math.readLittleEndian!{u32}(file, 32), 1_u32))
    let faces      = cast(u64, Math.readLittleEndian!{u32}(file, 36))
    let levels     = cast(u64, Math.max(Math.readLittleEndian!{u32}(file, 40), 1_u32))
    if vkFormat != 0
    {
        fail InvalidFormatError{"BasisLZ texture declares a Vulkan pixel format"}
    }

    if depth > 1
    {
        fail UnsupportedFormatError{"BasisLZ 3D textures are not supported"}
    }

    let width          = Math.max(baseWidth >> levelIndex, 1_u32)
    let height         = Math.max(Math.max(baseHeight, 1_u32) >> levelIndex, 1_u32)
    let imagesPerLevel = layers * faces
    try options.checkFrameCount(imagesPerLevel)
    if imageIndex >= imagesPerLevel
    {
        fail InvalidFormatError{"KTX2 image index is out of range"}
    }

    let hasAlpha = try hasAlphaSample(file, Math.readLittleEndian!{u32}(file, 48), Math.readLittleEndian!{u32}(file, 52))
    try options.checkImage(cast(s32, width), cast(s32, height), .RGBA8)

    var result: #returntype
    result.image.init(cast(s32, width), cast(s32, height), .RGBA8, .Straight)
    if not options.decodePixels and not compressedTarget
    {
        return result
    }

    let levelEntry  = 80 + cast(u64, levelIndex) * 24
    let levelOffset = Math.readLittleEndian!{u64}(file, levelEntry)
    let levelLength = Math.readLittleEndian!{u64}(file, levelEntry + 8)
    if levelData.count and levelData.count != levelLength
    {
        fail InvalidFormatError{"KTX2 level bytes disagree with the level index"}
    }

    if not levelData.count and (levelOffset > file.count or levelLength > file.count - levelOffset)
    {
        fail InvalidFormatError{"KTX2 level points outside the file"}
    }

    var basis     = try BasisLz.parse(file, levels * imagesPerLevel, hasAlpha)
    let level     = levelData.count ? levelData : file[levelOffset until levelOffset + levelLength]
    let descIndex = levelIndex * imagesPerLevel + imageIndex
    if compressedTarget
    {
        // The transfer function of the descriptor's basic block labels sRGB data.
        let isSrgb = file[cast(u64, Math.readLittleEndian!{u32}(file, 48)) + 4 + 10] == 2
        let blocks = try basis.transcode(level, descIndex, width, height, options.transcodeTarget)
        let format = transcodedBlockFormat(options.transcodeTarget, hasAlpha)
        try compressedTarget.initialize(format, deref unwrap compressedFrame, isSrgb, hasAlpha, .Straight, sourceTopDown, blocks.toSlice())
        return result
    }

    if options.blockPlacement == .Gpu
    {
        result.prepared = try basis.prepareImage(level, descIndex, width, height, sourceTopDown)
    }
    else
    {
        result.image.allocPixels()
        try basis.decodeImage(ref result.image, level, descIndex, sourceTopDown)
    }
    return result
}
