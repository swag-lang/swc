//! Format: GPU block-compression reconstruction shared by texture containers.
//! Supported: BC1 through BC7, UASTC LDR, two-dimensional ASTC, ETC2, EAC, and first-generation PVRTC blocks.
//! Not supported: Three-dimensional ASTC, or encoder-side compression.
//! Role: This file turns independently stored GPU blocks into packed raster samples.
//
#global #[Swag.StrictSafety]
#global namespace TextureBlocks

using Core, Core.Errors, Core.Math

internal enum Format
{
    None
    BC1
    BC2
    BC3
    BC4
    BC5
    BC6HUnsigned
    BC6HSigned
    BC7
    UASTC
    ASTC4x4
    ETC2RGB
    ETC2RGBA
    BC4Signed
    BC5Signed
    ETC2PunchThrough
    EacR11
    EacR11Signed
    EacRg11
    EacRg11Signed
    ASTC        // Any footprint, in the LDR profile.
    AstcHdr     // Any footprint, in the HDR profile.
    PVRTC2RGB
    PVRTC2RGBA
    PVRTC4RGB
    PVRTC4RGBA
}

internal func blockBytes(format: Format)->u64
{
    switch #complete format
    {
    case .None: unreachable

    case .BC1, .BC4, .BC4Signed, .ETC2RGB, .ETC2PunchThrough, .EacR11,
         .EacR11Signed, .PVRTC2RGB, .PVRTC2RGBA, .PVRTC4RGB, .PVRTC4RGBA:
        return 8

    case .BC2, .BC3, .BC5, .BC5Signed, .BC6HUnsigned, .BC6HSigned, .BC7,
         .UASTC, .ASTC4x4, .ETC2RGBA, .EacRg11, .EacRg11Signed, .ASTC, .AstcHdr:
        return 16
    }
}

internal func decodedFormat(format: Format)->PixelFormat
{
    switch format
    {
    case .BC6HUnsigned, .BC6HSigned, .BC5Signed, .EacRg11Signed: return .RGBF16
    case .BC4Signed, .EacR11Signed: return .GrayF16
    case .EacR11:  return .Gray16
    case .EacRg11: return .RGB16
    case .AstcHdr: return .RGBAF16
    default:       return .RGBA8
    }
}

// Blocks with unsigned or HDR float colors hold linear light. The signed ones hold vectors and data.
internal func colorEncoding(format: Format)->ColorEncoding =>
    format == .BC6HUnsigned or format == .BC6HSigned or format == .AstcHdr ? .Linear : .Unspecified

// Returns the encoded size of an image, whose partial edge blocks are stored whole.
internal func encodedBytes(format: Format, width, height: u32, footprint: Footprint = {})->u64
{
    if isPvrtc(format)
    {
        return pvrtcEncodedBytes(format, width, height)
    }

    let columns = (cast(u64, width) + footprint.width - 1) / footprint.width
    let rows    = (cast(u64, height) + footprint.height - 1) / footprint.height
    return columns * rows * blockBytes(format)
}

#[Swag.Inline]
func readBlockWord(source: [..] const u8)->u32 => Math.readLittleEndian!{u32}(source, 0)

#[Swag.Inline]
func colorPalette(source: [..] const u8, forceFourColors: bool)->Simd.U32x4
{
    const EndpointWords = cast(Simd.U8x16, [0_u8, 1, 0, 1, 0, 1, 0, 1, 2, 3, 2, 3, 2, 3, 2, 3])
    const HighShift     = cast(Simd.U16x8, [1_u16, 32, 2048, 0, 1, 32, 2048, 0])
    const HighMask      = cast(Simd.U16x8, [0xF800_u16, 0xFC00, 0xF800, 0, 0xF800, 0xFC00, 0xF800, 0])
    const RepeatShift   = cast(Simd.U16x8, [1_u16, 16, 2048, 0, 1, 16, 2048, 0])
    const RepeatMask    = cast(Simd.U16x8, [7_u16, 3, 7, 0, 7, 3, 7, 0])
    const OpaqueAlpha   = cast(Simd.U16x8, [0_u16, 0, 0, 255, 0, 0, 0, 255])

    // Expand both RGB565 words to 8-bit channels by repeating their high bits.
    let pair      = readBlockWord(source)
    let packed    = cast #bit(Simd.U8x16, Simd.splat(pair))
    let channels  = cast #bit(Simd.U16x8, Simd.shuffle(packed, EndpointWords))
    let high      = ((channels * HighShift) & HighMask) >> 8
    let low       = ((channels * RepeatShift) >> 13) & RepeatMask
    let endpoints = high | low | OpaqueAlpha
    let swapped   = cast #bit(Simd.U16x8, Simd.permute(cast #bit(Simd.U64x2, endpoints), cast(Simd.U64x2, [1_u64, 0])))

    var mixed: Simd.U16x8
    if forceFourColors or (pair & 0xFFFF) > (pair >> 16)
    {
        // The high product divides both RGB sums by three exactly through 765.
        mixed = Simd.mulHigh(endpoints + endpoints + swapped, Simd.splat(21846_u16))
    }
    else
    {
        const OpaqueColor = cast(Simd.U16x8, [65535_u16, 65535, 65535, 65535, 0, 0, 0, 0])
        mixed = ((endpoints + swapped) >> 1) & OpaqueColor
    }

    return cast #bit(Simd.U32x4, Simd.packUnsigned(cast #bit(Simd.S16x8, endpoints), cast #bit(Simd.S16x8, mixed)))
}

#[Swag.Inline]
func alphaPalette(source: [..] const u8)->u64
{
    const WeightsA7 = cast(Simd.U16x8, [7_u16, 0, 6, 5, 4, 3, 2, 1])
    const WeightsB7 = cast(Simd.U16x8, [0_u16, 7, 1, 2, 3, 4, 5, 6])
    const WeightsA5 = cast(Simd.U16x8, [5_u16, 0, 4, 3, 2, 1, 0, 0])
    const WeightsB5 = cast(Simd.U16x8, [0_u16, 5, 1, 2, 3, 4, 0, 0])
    const LastValue = cast(Simd.U16x8, [0_u16, 0, 0, 0, 0, 0, 0, 255])
    let a = Simd.splat(cast(u16, source[0]))
    let b = Simd.splat(cast(u16, source[1]))

    // The high half of the scaled product divides exactly over these byte sums.
    let words = source[0] > source[1]
                ? Simd.mulHigh(a * WeightsA7 + b * WeightsB7, Simd.splat(9363_u16))
                : Simd.mulHigh(a * WeightsA5 + b * WeightsB5, Simd.splat(13108_u16)) | LastValue
    let values = cast #bit(Simd.S16x8, words)
    return cast #bit(Simd.U64x2, Simd.packUnsigned(values, values))[0]
}

#[Swag.Inline]
func loadAlphaBits(source: [..] const u8)->u64 => Math.readLittleEndian!{u64}(source, 0)

// Map the four two-bit color indices in each encoded row to RGBA byte offsets.
#[Swag.ConstExpr]
func bc1RowShuffles()->[256] Simd.U8x16
{
    var result: #returntype
    for row in result.count
    {
        var shuffle: [16] u8
        for lane in shuffle.count
        {
            let index = (row >> ((lane / 4) * 2)) & 3
            shuffle[lane] = cast(u8, (index * 4 + lane % 4))
        }

        result[row] = cast(Simd.U8x16, shuffle)
    }

    return result
}

const ColorRowShuffles = bc1RowShuffles()

#[Swag.Inline]
func alphaRow(palette: u64, indices: u16)->Simd.U32x4
{
    // Bring each three-bit index to bit 9 in two lanes and replicate the key over RGBA.
    const Shift = cast(Simd.U16x8, [512_u16, 512, 64, 64, 8, 8, 1, 1])
    let keys   = ((Simd.splat(indices) * Shift) >> 9) & 7_u16
    let lookup = cast #bit(Simd.U8x16, Simd.splat(palette))
    return cast #bit(Simd.U32x4, Simd.shuffle(lookup, cast #bit(Simd.U8x16, (keys * 257_u16))))
}

#[Swag.Inline]
private func alphaBlock(palette: u64, indices: u64)->Simd.U8x16
{
    // Each group uses the same three source bytes, laid out as eight little-endian words.
    const FirstWords  = cast(Simd.U8x16, [0_u8, 1, 0, 1, 0, 1, 1, 2, 1, 2, 1, 2, 2, 3, 2, 3])
    const SecondWords = cast(Simd.U8x16, [3_u8, 4, 3, 4, 3, 4, 4, 5, 4, 5, 4, 5, 5, 6, 5, 6])
    const Shifts      = cast(Simd.U16x8, [8192_u16, 1024, 128, 4096, 512, 64, 2048, 256])
    let packed = cast #bit(Simd.U8x16, Simd.splat(indices))
    let first  = cast #bit(Simd.U16x8, Simd.shuffle(packed, FirstWords))
    let second = cast #bit(Simd.U16x8, Simd.shuffle(packed, SecondWords))
    let low    = cast #bit(Simd.S16x8, ((first * Shifts) >> 13))
    let high   = cast #bit(Simd.S16x8, ((second * Shifts) >> 13))
    let lookup = cast #bit(Simd.U8x16, Simd.splat(palette))
    return Simd.shuffle(lookup, Simd.packUnsigned(low, high))
}

#[Swag.Inline]
private func storeChannelBlock!{FMT: Format}(target: [..] u8, first, rowStep: s64, red, green: Simd.U8x16)
{
    let opaque = Simd.splat(255_u8)
    let blue   = FMT == .BC4 ? red : Simd.splat(0_u8)
    let lowRG  = cast #bit(Simd.U16x8, Simd.interleaveLow(red, green))
    let highRG = cast #bit(Simd.U16x8, Simd.interleaveHigh(red, green))
    let lowBA  = cast #bit(Simd.U16x8, Simd.interleaveLow(blue, opaque))
    let highBA = cast #bit(Simd.U16x8, Simd.interleaveHigh(blue, opaque))
    Slice.storeAt(target, cast(u64, first), cast #bit(Simd.U32x4, Simd.interleaveLow(lowRG, lowBA)))
    Slice.storeAt(target, cast(u64, first + rowStep), cast #bit(Simd.U32x4, Simd.interleaveHigh(lowRG, lowBA)))
    Slice.storeAt(target, cast(u64, first + 2 * rowStep), cast #bit(Simd.U32x4, Simd.interleaveLow(highRG, highBA)))
    Slice.storeAt(target, cast(u64, first + 3 * rowStep), cast #bit(Simd.U32x4, Simd.interleaveHigh(highRG, highBA)))
}

#[Swag.Inline]
private func explicitAlphaBlock(indices: u64)->Simd.U8x16
{
    let bytes   = cast #bit(Simd.U8x16, Simd.splat(indices))
    let low     = bytes & 15_u8
    let high    = cast #bit(Simd.U8x16, (cast #bit(Simd.U16x8, bytes) >> 4)) & 15_u8
    let nibbles = Simd.interleaveLow(low, high)
    return nibbles | cast #bit(Simd.U8x16, (cast #bit(Simd.U16x8, nibbles) << 4))
}

// Returns the entry of an alpha palette that the three low bits of `code` select.
#[Swag.Inline]
private func paletteValue(palette, code: u64)->u32 => cast(u32, (palette >> ((code & 7) * 8)) & 255)

// How the blocks of a picture lie in the rows of pixels that a function decodes.
struct BlockShape
{
    width:     u64      // Pixels of a row.
    stride:    u64      // Bytes of a row.
    columns:   u64      // Blocks of a row of blocks.
    oneBlock:  u64      // Bytes of a block.
    topDown:   bool     // The first block belongs to the last rows of pixels.
    footprint: Footprint
}

private func decodeRgbaBlockRange!{FMT: Format}(pixels: [..] u8, shape: *const BlockShape, source: [..] const u8)
{
    let width     = shape.width
    let columns   = shape.columns
    let oneBlock  = shape.oneBlock
    let rowStride = cast(s64, shape.stride)
    let height    = pixels.count / shape.stride
    let rowStep   = shape.topDown ? -rowStride : rowStride
    for blockY in (height + 3) / 4
    {
        let firstY    = blockY * 4
        let countY    = Math.min(4_u64, height - firstY)
        let sourceRow = source[blockY * columns * oneBlock to][until columns * oneBlock]
        let targetY   = shape.topDown ? height - firstY - 1 : firstY
        let targetRow = cast(s64, targetY) * rowStride
        for blockX in columns
        {
            let firstX = blockX * 4
            let countX = Math.min(4_u64, width - firstX)
            let block  = sourceRow[blockX * oneBlock to][until oneBlock]
            let corner = targetRow + cast(s64, firstX) * 4

            #static if FMT == .BC7 or
                       FMT == .UASTC or
                       FMT == .ETC2RGB or
                       FMT == .ETC2RGBA or
                       FMT == .ETC2PunchThrough
            {
                var rgba: [16] u32
                #static if FMT == .BC7
                {
                    decodeBc7Block(block, ref rgba)
                }
                else if FMT == .UASTC
                {
                    Uastc.decodeBlock(block, ref rgba)
                }
                else if FMT == .ETC2RGB or FMT == .ETC2PunchThrough
                {
                    decodeEtc2Block!{FMT == .ETC2PunchThrough}(block, ref rgba)
                }
                else
                {
                    // The EAC alpha block precedes the color block.
                    decodeEtc2Block(block[8 to], ref rgba)
                    decodeEacAlpha(block, ref rgba)
                }

                for row in countY
                {
                    let target = pixels[cast(u64, corner + cast(s64, row) * rowStep) to][until countX * 4]
                    Slice.copy(target, Slice.asBytes(rgba[row * 4 to][until countX]))
                }

                continue
            }

            var colors:                      Simd.U32x4
            var firstPalette, secondPalette: u64
            var firstIndices, secondIndices: u64
            var colorIndices:                u32
            #static if FMT == .BC1 or FMT == .BC2 or FMT == .BC3
            {
                let colorBlock = FMT == .BC1 ? block : block[8 to]
                colors       = colorPalette(colorBlock, FMT != .BC1)
                colorIndices = readBlockWord(colorBlock[4 to])
            }

            #static if FMT == .BC2
            {
                firstIndices = loadAlphaBits(block)
            }
            else if FMT == .BC3 or FMT == .BC4 or FMT == .BC5
            {
                firstPalette = alphaPalette(block)
                firstIndices = loadAlphaBits(block) >> 16
            }

            #static if FMT == .BC5
            {
                secondPalette = alphaPalette(block[8 to])
                secondIndices = loadAlphaBits(block[8 to ]) >> 16
            }

            #static if FMT == .BC4 or FMT == .BC5
            {
                if countX == 4 and countY == 4
                {
                    let red = alphaBlock(firstPalette, firstIndices)
                    #static if FMT == .BC4
                    {
                        storeChannelBlock!{Format.BC4}(pixels, corner, rowStep, red, red)
                    }
                    else
                    {
                        let green = alphaBlock(secondPalette, secondIndices)
                        storeChannelBlock!{Format.BC5}(pixels, corner, rowStep, red, green)
                    }

                    continue
                }
            }

            var blockAlpha: Simd.U8x16
            #static if FMT == .BC2 or FMT == .BC3
            {
                if countX == 4
                {
                    #static if FMT == .BC2
                    {
                        blockAlpha = explicitAlphaBlock(firstIndices)
                    }
                    else
                    {
                        blockAlpha = alphaBlock(firstPalette, firstIndices)
                    }
                }
            }

            // Clip partial blocks once and write each visible row as packed RGBA words.
            for row in countY
            {
                let target = pixels[cast(u64, corner + cast(s64, row) * rowStep) to][until countX * 4]
                if countX == 4
                {
                    var rgba: Simd.U32x4
                    #static if FMT == .BC4 or FMT == .BC5
                    {
                        let red = alphaRow(firstPalette, cast(u16, ((firstIndices >> (row * 12)) & 0xFFF)))
                        #static if FMT == .BC4
                        {
                            rgba = red | 0xFF000000_u32
                        }
                        else
                        {
                            let green = alphaRow(secondPalette, cast(u16, ((secondIndices >> (row * 12)) & 0xFFF)))
                            rgba = (red & 255_u32) | (green & 0xFF00_u32) | 0xFF000000_u32
                        }
                    }
                    else
                    {
                        let palette = cast #bit(Simd.U8x16, colors)
                        let indices = (colorIndices >> (row * 8)) & 255
                        rgba = cast #bit(Simd.U32x4, Simd.shuffle(palette, ColorRowShuffles[indices]))
                        #static if FMT == .BC2 or FMT == .BC3
                        {
                            const AlphaByteOffsets = cast(Simd.U8x16, [128_u8, 128, 128, 0, 128, 128, 128, 1, 128, 128, 128, 2, 128, 128, 128, 3])
                            let offsets = AlphaByteOffsets + Simd.splat(cast(u8, row * 4))
                            let alpha   = cast #bit(Simd.U32x4, Simd.shuffle(blockAlpha, offsets))
                            rgba = (rgba & 0x00FFFFFF_u32) | alpha
                        }
                    }

                    Slice.storeAt(target, 0, rgba)
                    continue
                }

                for column in countX
                {
                    let pixel = row * 4 + column
                    #static if FMT == .BC4
                    {
                        let value = paletteValue(firstPalette, firstIndices >> (pixel * 3))
                        Slice.storeAt(target, column * 4, 0xFF000000 | (value * 0x010101))
                    }
                    else if FMT == .BC5
                    {
                        let red   = paletteValue(firstPalette, firstIndices >> (pixel * 3))
                        let green = paletteValue(secondPalette, secondIndices >> (pixel * 3))
                        Slice.storeAt(target, column * 4, 0xFF000000 | red | (green << 8))
                    }
                    else
                    {
                        let entries = cast([4] u32, colors)
                        let rgb     = entries[(colorIndices >> (pixel * 2)) & 3]
                        #static if FMT == .BC2
                        {
                            let alpha = cast(u32, ((firstIndices >> (pixel * 4)) & 15)) * 17
                            Slice.storeAt(target, column * 4, (rgb & 0x00FFFFFF) | (alpha << 24))
                        }
                        else if FMT == .BC3
                        {
                            let alpha = paletteValue(firstPalette, firstIndices >> (pixel * 3))
                            Slice.storeAt(target, column * 4, (rgb & 0x00FFFFFF) | (alpha << 24))
                        }
                        else
                        {
                            Slice.storeAt(target, column * 4, rgb)
                        }
                    }
                }
            }
        }
    }
}

private const ParallelOutputBytes = 64_u64 * 1024 * 1024

// Smallest texture worth splitting between workers. Interpolated color blocks cost a few cycles
// per texel, whereas the formats with many modes spend an order of magnitude longer on each block.
#[Swag.ConstExpr]
private func parallelBlocks(format: Format)->u64
{
    switch format
    {
    case .BC1, .BC2, .BC3, .BC4, .BC5: return 65_536
    default: return 4_096
    }
}

private func repeatedTextureBlock(source: [..] const u8, blockSize: u64)->bool
{
    let size    = source.count
    let last    = source[size - blockSize to]
    var pattern = blockSize == 8 ? Simd.splat(0_u8) : Slice.loadAt!{Simd.U8x16}(source, 0)
    if blockSize == 8
    {
        let word = Slice.loadAt!{u64}(source, 0)
        if Slice.loadAt!{u64}(last, 0) != word
        {
            return false
        }

        pattern = cast #bit(Simd.U8x16, Simd.splat(word))
    }
    else if not Simd.allTrue(Slice.loadAt!{Simd.U8x16}(last, 0) == pattern)
    {
        return false
    }

    var offset = blockSize == 8 ? 0_u64 : 16_u64
    while size - offset >= 16
    {
        if not Simd.allTrue(Slice.loadAt!{Simd.U8x16}(source, offset) == pattern)
        {
            return false
        }

        offset += 16
    }

    // A remaining eight-byte block was compared with the pattern above.
    return true
}

private func fillRepeatedTexture!{FMT: Format}(image: *Image, source: [..] const u8, blockSize: u64, sourceTopDown: bool)
    where lends image
{
    var tile  = Image.create(4, 4, .RGBA8)
    let shape = BlockShape{width: 4, stride: 16, columns: 1, oneBlock: blockSize}
    decodeRgbaBlockRange!{FMT}(tile.pixels.toSlice(), ref shape, source[until blockSize])
    let width     = cast(u64, image.width)
    let height    = cast(u64, image.height)
    let rowBytes  = cast(u64, image.rowStride)
    let pixels    = image.pixels.toSlice()
    let firstRows = Math.min(height, 4_u64)
    for y in firstRows
    {
        let tileRow = sourceTopDown ? (height - y - 1) & 3 : y
        let sample  = tile.pixels.toSlice()[tileRow * 16 to][until 16]
        let pattern = Slice.loadAt!{Simd.U8x16}(sample, 0)
        let target  = pixels[y * rowBytes to][until rowBytes]
        for i in width / 4
        {
            Slice.storeAt(target, i * 16, pattern)
        }

        if width & 3
        {
            Slice.copy(target[(width & ~3_u64) * 4 to][until (width & 3) * 4], sample[until (width & 3) * 4])
        }
    }

    let workers = image.byteCount >= ParallelOutputBytes ? cast(u64, Swag.workerCount()) : 0
    if workers > 1 and height - firstRows >= 8
    {
        let remaining = height - firstRows
        let batchRows = (remaining + workers - 1) / workers
        var first: Array!{u8}
        first.add(image.pixels.toSlice()[until firstRows * rowBytes])
        let batches = Swag.partsOf(image.pixels.toSlice()[firstRows * rowBytes until], batchRows * rowBytes)
        parallel for |batches, const first, rowBytes, batchRows| batch in batches.count()
        {
            let rows = batches[batch]
            for index in rows.count / rowBytes
            {
                // Four rows come before the first batch.
                let y = batch * batchRows + index
                Slice.copy(rows[index * rowBytes to][until rowBytes], first.toSlice()[(y & 3) * rowBytes to][until rowBytes])
            }
        }
    }
    else
    {
        for y in firstRows until height
        {
            Slice.copy(pixels[y * rowBytes to][until rowBytes], pixels[(y & 3) * rowBytes to][until rowBytes])
        }
    }
}

private func decodeBlockRange!{FMT: Format}(pixels: [..] u8, shape: *const BlockShape, source: [..] const u8)
{
    #static if FMT == .BC6HUnsigned or FMT == .BC6HSigned
    {
        decodeBc6hRange!{FMT == .BC6HSigned}(pixels, shape, source)
    }
    else if FMT == .ASTC or FMT == .AstcHdr
    {
        decodeAstcRange!{FMT == .AstcHdr}(pixels, shape, source)
    }
    else if isSampleFormat(FMT)
    {
        decodeSampleRange!{FMT}(pixels, shape, source)
    }
    else
    {
        decodeRgbaBlockRange!{FMT}(pixels, shape, source)
    }
}

private func decodeBlocks!{FMT: Format}(image: *Image, source: [..] const u8, columns, rows, oneBlock: u64, sourceTopDown: bool, footprint: Footprint = {})
    where lends image
{
    #static if decodedFormat(FMT) == .RGBA8 and FMT != .ASTC
    {
        if image.byteCount >= 1024 * 1024 and repeatedTextureBlock(source, oneBlock)
        {
            fillRepeatedTexture!{FMT}(image, source, oneBlock, sourceTopDown)
            return
        }
    }

    let shape: BlockShape = {
        width: cast(u64, image.width),
        stride: cast(u64, image.rowStride),
        columns: columns,
        oneBlock: oneBlock,
        topDown: sourceTopDown,
        footprint: footprint}
    let pixels = image.pixels.toSlice()[until cast(u64, image.height) * shape.stride]
    if columns * rows >= parallelBlocks(FMT) and rows >= 8
    {
        let workers = cast(u64, Swag.workerCount())
        if workers > 1
        {
            // A last row of blocks that the picture cuts is decoded apart, so that each batch has whole blocks.
            let blockRow     = footprint.height * shape.stride
            let cutBytes     = pixels.count % blockRow
            let wholeRows    = pixels.count / blockRow
            let whole        = sourceTopDown ? pixels[cutBytes to] : pixels[until wholeRows * blockRow]
            let rowsPerBatch = Math.max(1_u64, rows / (4 * (workers + 1)))
            let plan         = {shape: shape, wholeRows: wholeRows, rowsPerBatch: rowsPerBatch}
            let batches      = Swag.partsOf(whole, rowsPerBatch * blockRow)
            parallel for |batches, source, const plan| batch in batches.count()
            {
                let shape     = ref plan.shape
                let part      = batches[batch]
                let count     = part.count / (shape.footprint.height * shape.stride)
                let lower     = batch * plan.rowsPerBatch
                let first     = shape.topDown ? plan.wholeRows - lower - count : lower
                let sourceRow = shape.columns * shape.oneBlock
                decodeBlockRange!{FMT}(part, shape, source[first * sourceRow to][until count * sourceRow])
            }

            if cutBytes
            {
                let cut = sourceTopDown ? pixels[until cutBytes] : pixels[wholeRows * blockRow to]
                decodeBlockRange!{FMT}(cut, ref shape, source[wholeRows * columns * oneBlock to])
            }

            return
        }
    }

    decodeBlockRange!{FMT}(pixels, ref shape, source)
}

internal func decode(image: *Image, source: [..] const u8, format: Format, sourceTopDown = true, footprint: Footprint = {}) fail
    where lends image
{
    if isPvrtc(format)
    {
        try decodePvrtc(image, source, format, sourceTopDown)
        return
    }

    let columns  = (cast(u64, image.width) + footprint.width - 1) / footprint.width
    let rows     = (cast(u64, image.height) + footprint.height - 1) / footprint.height
    let oneBlock = blockBytes(format)
    if columns > Swag.U64.Max / rows or columns * rows > source.count / oneBlock
    {
        fail InvalidFormatError{"block-compressed texture data is truncated"}
    }

    // A UASTC block with an undefined mode or pattern has no texels; reject it before decoding in parallel.
    if format == .UASTC
    {
        for block in columns * rows where not Uastc.isValidBlock(source[block * Uastc.BlockBytes until (block + 1) * Uastc.BlockBytes])
        {
            fail InvalidFormatError{"UASTC block has an undefined mode or partition pattern"}
        }
    }

    let blocks = source[until columns * rows * oneBlock]
    switch #complete format
    {
    case .None, .PVRTC2RGB, .PVRTC2RGBA, .PVRTC4RGB, .PVRTC4RGBA: unreachable
    case .BC1:              decodeBlocks!{.BC1}(image, blocks, columns, rows, oneBlock, sourceTopDown)
    case .BC2:              decodeBlocks!{.BC2}(image, blocks, columns, rows, oneBlock, sourceTopDown)
    case .BC3:              decodeBlocks!{.BC3}(image, blocks, columns, rows, oneBlock, sourceTopDown)
    case .BC4:              decodeBlocks!{.BC4}(image, blocks, columns, rows, oneBlock, sourceTopDown)
    case .BC5:              decodeBlocks!{.BC5}(image, blocks, columns, rows, oneBlock, sourceTopDown)
    case .BC6HUnsigned:     decodeBlocks!{.BC6HUnsigned}(image, blocks, columns, rows, oneBlock, sourceTopDown)
    case .BC6HSigned:       decodeBlocks!{.BC6HSigned}(image, blocks, columns, rows, oneBlock, sourceTopDown)
    case .BC7:              decodeBlocks!{.BC7}(image, blocks, columns, rows, oneBlock, sourceTopDown)
    case .UASTC:            decodeBlocks!{.UASTC}(image, blocks, columns, rows, oneBlock, sourceTopDown)
    case .ETC2RGB:          decodeBlocks!{.ETC2RGB}(image, blocks, columns, rows, oneBlock, sourceTopDown)
    case .ETC2RGBA:         decodeBlocks!{.ETC2RGBA}(image, blocks, columns, rows, oneBlock, sourceTopDown)
    case .BC4Signed:        decodeBlocks!{.BC4Signed}(image, blocks, columns, rows, oneBlock, sourceTopDown)
    case .BC5Signed:        decodeBlocks!{.BC5Signed}(image, blocks, columns, rows, oneBlock, sourceTopDown)
    case .ETC2PunchThrough: decodeBlocks!{.ETC2PunchThrough}(image, blocks, columns, rows, oneBlock, sourceTopDown)
    case .EacR11:           decodeBlocks!{.EacR11}(image, blocks, columns, rows, oneBlock, sourceTopDown)
    case .EacR11Signed:     decodeBlocks!{.EacR11Signed}(image, blocks, columns, rows, oneBlock, sourceTopDown)
    case .EacRg11:          decodeBlocks!{.EacRg11}(image, blocks, columns, rows, oneBlock, sourceTopDown)
    case .EacRg11Signed:    decodeBlocks!{.EacRg11Signed}(image, blocks, columns, rows, oneBlock, sourceTopDown)
    case .ASTC, .ASTC4x4:   decodeBlocks!{.ASTC}(image, blocks, columns, rows, oneBlock, sourceTopDown, footprint)
    case .AstcHdr:          decodeBlocks!{.AstcHdr}(image, blocks, columns, rows, oneBlock, sourceTopDown, footprint)
    }
}
