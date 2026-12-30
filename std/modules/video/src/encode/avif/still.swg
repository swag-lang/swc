#global namespace Avif
#global internal
#global #[Swag.StrictSafety]

using Core, Core.Errors, Core.Math

const MaxDimension   = 4096_u32
const MaxPictureSize = 8_912_896_u32     // AV1 level 5.0.
private const MaxTileSuperblocks = (4096 * 2304) / (64 * 64)

func supportsPicture(width, height: u32)->bool
{
    if not width or not height or width > MaxDimension or height > MaxDimension
    {
        return false
    }

    let rows    = (height + 63) / 64
    let columns = (width + 63) / 64
    return width * height <= MaxPictureSize and rows * columns <= MaxTileSuperblocks
}

const ColorPrimaries          = 1_u32      // BT.709.
const TransferCharacteristics = 13_u32     // sRGB.
const MatrixCoefficients      = 1_u32      // BT.709.

func appendObu(target: *Array!{u8}, kind: u8, payload: [..] const u8)
    where ends target.buffer
    where target.buffer apart from payload
{
    target.add((kind << 3) | 2)
    var size = payload.count
    while size >= 128
    {
        target.add(cast(u8, ((size & 127) | 128)))
        size >>= 7
    }

    target.add(cast(u8, size))
    target.add(payload)
}

func imageLevel(width, height: u32)->u32
{
    let area = width * height
    if area <= 147_456 and width <= 2048 and height <= 1152
    {
        return 0
    }

    if area <= 665_856 and height <= 2448
    {
        return 4
    }

    if area <= 1_065_024 and height <= 3096
    {
        return 5
    }

    if area <= 2_359_296 and height <= 3456
    {
        return 8
    }

    return 12
}

func sequenceHeader!{Color: bool = false, Depth: u32 = 8}(width, height: u32)->Array!{u8}
{
    var header: HeaderBits
    let widthBits  = Math.max(1_u32, bitWidth(width - 1))
    let heightBits = Math.max(1_u32, bitWidth(height - 1))
    let profile    = Color ? 1_u32 : Depth == 12 ? 2_u32 : 0_u32
    header.write(profile, 3)     // High 4:4:4, Professional 12-bit monochrome, or Main monochrome.
    header.write(1, 1)           // Still picture.
    header.write(1, 1)           // Reduced still picture header.
    header.write(imageLevel(width, height), 5)
    header.write(widthBits - 1, 4)
    header.write(heightBits - 1, 4)
    header.write(width - 1, widthBits)
    header.write(height - 1, heightBits)
    header.write(0, 6)     // 64×64 superblocks, no intra filters, super-resolution, CDEF or restoration.
    header.write(cast(u32, Depth > 8), 1)     // High bit depth.
    if Depth == 12
    {
        header.write(1, 1)     // Professional profile uses 12-bit samples.
    }

    #static if not Color
    {
        header.write(1, 1)     // Main profile explicitly signals monochrome.
    }

    header.write(1, 1)     // Explicit SDR color description.
    header.write(ColorPrimaries, 8)
    header.write(TransferCharacteristics, 8)
    header.write(Color ? 0 : MatrixCoefficients, 8)
    #static if Color
    {
        header.write(0, 1)     // Shared U and V quantizer deltas. Identity implies full range.
    }
    else
    {
        header.write(1, 1)     // Full range.
    }

    header.write(0, 1)     // No film grain.
    header.write(1, 1)     // Trailing one bit.
    header.align()
    return #move header.bytes
}

func frameHeader!{Color: bool = false, Adaptive: bool = false}(width, height: u32)->Array!{u8}
{
    var header: HeaderBits
    header.write(Adaptive ? 0 : 1, 1)     // Disable entropy probability adaptation.
    header.write(1, 1)     // Allow palette prediction.
    header.write(0, 1)     // The intra frame determines integer motion implicitly.
    header.write(0, 1)     // Render size equals frame size.
    header.write(0, 1)     // No intra block copy.
    header.write(1, 1)     // Uniform tile spacing.
    if width > 64
    {
        header.write(0, 1)     // One tile column.
    }

    if height > 64
    {
        header.write(0, 1)     // One tile row.
    }

    header.write(0, 8)     // Base quantizer zero.
    header.write(0, 1)     // No luma DC quantizer delta.
    #static if Color
    {
        header.write(0, 2)     // No chroma DC or AC quantizer deltas.
    }

    header.write(0, 1)     // No quantization matrices.
    header.write(0, 1)     // No segmentation.
    header.write(0, 1)     // Full transform set.
    header.align()
    return #move header.bytes
}

struct EncodedPaletteBlockFor!{Sample}
{
    luma:   SamplePalette!{Sample}
    chroma: ChromaPalette

    // The last entry marks missing neighbours in the palette map.
    lumaMap:   [65] u8
    chromaMap: [65] u8
}

alias EncodedPaletteBlock = EncodedPaletteBlockFor!{u8}

struct TileWriterFor!{Sample, Depth: u32 = 8}
{
    writer:        SymbolWriter
    palettes:      Array!{SamplePalette!{Sample}}
    chroma:        Array!{Palette}
    pixels:        [..] const u8
    width:         u32
    height:        u32
    paddedWidth:   u32
    paddedHeight:  u32
    bottomUp:      bool
    models:        TileCdfs
    compactPlans:  maybe [..] const ColorPlan = null
    compactWeight: u32
}

alias TileWriter = TileWriterFor!{u8, 8}

impl TileWriterFor
{
    mtd readBlock!{Color: bool}(x, y: u32, result: [..] Sample, chromaPairs: [..] u16)
    {
        for row in 8
        {
            let visible = Math.min(y + cast(u32, row), .height - 1)
            let source  = (.bottomUp ? .height - 1 - visible : visible) * .width
            for col in 8
            {
                let offset = source + Math.min(x + cast(u32, col), .width - 1)
                #static if Color
                {
                    let rgb = offset * 3
                    result[row * 8 + col]      = .pixels[rgb + 1]
                    chromaPairs[row * 8 + col] = (cast(u16, .pixels[rgb + 2]) << 8) | .pixels[rgb]
                }
                else
                {
                    #static if #sizeof(Sample) == 2
                    {
                        const Maximum = (1_u32 << Depth) - 1
                        let sample = Slice.loadAt!{u16}(.pixels, offset * #sizeof(u16))
                        result[row * 8 + col] = cast(u16, (cast(u32, sample) * Maximum + 32767) / 65535)
                    }
                    else
                    {
                        result[row * 8 + col] = .pixels[offset]
                    }
                }
            }
        }
    }

    #[Swag.Inline]
    mtd writeResolvedBlock!{Color: bool, Adaptive: bool}(x, y: u32, block: *const EncodedPaletteBlockFor!{Sample})
        where ends .writer.pending
    {
        // All neighbouring leaves are 8×8. They do not select a smaller partition.
        .writer.writeModel!{Adaptive}(0, Partition8[0], ref .models.partitions[0])
        let context = cast(u32, x > 0) + cast(u32, y > 0)
        .writer.writeModel!{Adaptive}(1, SkipCdf[context], ref .models.skip[context])
        .writer.writeModel!{Adaptive}(0, DcModeCdf, ref .models.lumaMode)
        #static if Color
        {
            .writer.writeModel!{Adaptive}(0, DcChromaModeCdf, ref .models.chromaMode)
        }

        .writer.writeModel!{Adaptive}(1, PaletteModeCdf[0][context], ref .models.lumaPaletteMode[0][context])

        let palette = ref block.luma
        .writer.writeModel!{Adaptive}(palette.count - 2, PaletteSizeCdf[0], ref .models.lumaSize[0])

        let blocksPerRow = .paddedWidth / 8
        let slot         = (y / 8) * blocksPerRow + x / 8
        var above, left: SamplePalette!{Sample}

        // The palette cache does not cross a superblock row at the top.
        if y % 64
        {
            above = .palettes[slot - blocksPerRow]
        }

        if x
        {
            left = .palettes[slot - 1]
        }

        .writer.writePalette!{false, Color or #sizeof(Sample) == 2, Sample, Depth}(palette, ref above, ref left)
        .palettes[slot] = deref palette
        #static if Color
        {
            .writeChromaPalette!{Adaptive}(block.chroma, x, y, slot, blocksPerRow)
        }

        .writer.writePaletteMap!{false, Adaptive}(block.lumaMap, palette.count, ref .models.lumaMap[palette.count - 2])
        #static if Color
        {
            let chromaCount = block.chroma.u.count
            .writer.writePaletteMap!{true, Adaptive}(block.chromaMap, chromaCount, ref .models.chromaMap[chromaCount - 2])
        }
    }

    mtd writeBlock!{Color: bool, Adaptive: bool, Compact: bool}(x, y: u32)
        where ends .writer.pending
    {
        var block: EncodedPaletteBlockFor!{Sample}
        block.lumaMap[64]   = 8
        block.chromaMap[64] = 8
        #static if Compact
        {
            if x + 8 <= .width and y + 8 <= .height
            {
                let slot  = (y / 8 * (.width / 8) + x / 8) * 2
                let plans = unwrap .compactPlans
                buildCompactBlock(ref block, ref plans[slot], ref plans[slot + 1], .compactWeight)
                .writeResolvedBlock!{Color, Adaptive}(x, y, ref block)
                return
            }
        }

        var luma:  [64] Sample
        var pairs: [64] u16
        .readBlock!{Color}(x, y, luma, pairs)
        #static if #sizeof(Sample) == 2
        {
            block.luma = makePalette!{Depth, u16}(luma)
            mapGrayHighPalette!{Depth}(ref block.luma, luma, block.lumaMap)
        }
        else
        {
            block.luma = makePalette(luma)
            mapPalette(ref block.luma, luma, block.lumaMap)
        }

        #static if Color
        {
            block.chroma = makeChromaPalette(pairs, block.chromaMap[until pairs.count])
        }

        .writeResolvedBlock!{Color, Adaptive}(x, y, ref block)
    }

    mtd writePartition!{Color: bool, Adaptive: bool, Compact: bool}(x, y, size: u32)
        where ends .writer.pending
    {
        if x >= .paddedWidth or y >= .paddedHeight
        {
            return
        }

        if size == 8
        {
            .writeBlock!{Color, Adaptive, Compact}(x, y)
            return
        }

        let half    = size / 2
        let rows    = y + half < .paddedHeight
        let columns = x + half < .paddedWidth
        let context = 2 * cast(u32, x > 0) + cast(u32, y > 0)
        let cdf     = size == 64 ? Partition64[context] : size == 32 ? Partition32[context] : Partition16[context]
        let index   = (bitWidth(size) - 4) * PartitionContextCount + context
        let model   = ref .models.partitions[index]
        if rows and columns
        {
            .writer.writeModel!{Adaptive}(3, cdf, model)
        }
        else if rows or columns
        {
            // At an edge, AV1 combines the infeasible partitions into a binary split choice.
            let edge = splitEdgeCdf(Adaptive ? model.bounds[0 until model.symbols] : cdf, columns)
            .writer.writeSymbol(1, edge)
        }

        .writePartition!{Color, Adaptive, Compact}(x, y, half)
        .writePartition!{Color, Adaptive, Compact}(x + half, y, half)
        .writePartition!{Color, Adaptive, Compact}(x, y + half, half)
        .writePartition!{Color, Adaptive, Compact}(x + half, y + half, half)
    }
}

func encodeAv1!{Color: bool = false, Adaptive: bool = false, Sample = u8, Depth: u32 = 8}(width, height: u32, pixels: [..] const u8, bottomUp = false)->Array!{u8} fail
{
    if not supportsPicture(width, height) or pixels.count != width * height * (Color ? 3 : #sizeof(Sample))
    {
        fail UnsupportedFormatError{"AVIF palette encoding requires a supported single-tile picture and a matching buffer"}
    }

    var tile = TileWriterFor!{Sample, Depth}{width: width, height: height, pixels: pixels, bottomUp: bottomUp,
                                             paddedWidth: (width + 7) & ~7_u32, paddedHeight: (height + 7) & ~7_u32}
    return finishAv1!{Color, Adaptive, false, Sample, Depth}(ref tile)
}

func finishAv1!{Color: bool, Adaptive: bool, Compact: bool, Sample = u8, Depth: u32 = 8}(tile: *TileWriterFor!{Sample, Depth})->Array!{u8}
    where ends tile.chroma
    where ends tile.palettes
    where ends tile.writer.pending
{
    let width  = tile.width
    let height = tile.height
    #static if Adaptive
    {
        tile.models = InitialTileCdfs
    }

    let slots = tile.paddedWidth / 8 * (tile.paddedHeight / 8)
    tile.palettes.resize(slots)
    #static if Color
    {
        tile.chroma.resize(slots)
    }

    for var y = 0_u32; y < height; y += 64
    {
        for var x = 0_u32; x < width; x += 64
        {
            tile.writePartition!{Color, Adaptive, Compact}(x, y, 64)
        }
    }

    let sequence = sequenceHeader!{Color, Depth}(width, height)
    var frame    = frameHeader!{Color, Adaptive}(width, height)
    let entropy  = tile.writer.finish()
    frame.add(entropy.toSlice())
    var data: Array!{u8}
    appendObu(ref data, 1, sequence.toSlice())
    appendObu(ref data, 6, frame.toSlice())
    return #move data
}
