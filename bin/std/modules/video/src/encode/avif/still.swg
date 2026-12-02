#global namespace Avif
#global internal

using Core, Core.Errors

const MaxDimension = 1024_u32
const ColorPrimaries = 1_u32 // BT.709.
const TransferCharacteristics = 13_u32 // sRGB.
const MatrixCoefficients = 1_u32 // BT.709.

func appendObu(target: *Array!{u8}, kind: u8, payload: const [..] u8)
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
    if area <= 147_456
    {
        return 0
    }
    if area <= 665_856
    {
        return 4
    }

    return 5
}

func sequenceHeader(width, height: u32)->Array!{u8}
{
    var header: HeaderBits
    let widthBits  = Math.max(1_u32, bitWidth(width - 1))
    let heightBits = Math.max(1_u32, bitWidth(height - 1))
    header.write(0, 3) // Main profile.
    header.write(1, 1) // Still picture.
    header.write(1, 1) // Reduced still picture header.
    header.write(imageLevel(width, height), 5)
    header.write(widthBits - 1, 4)
    header.write(heightBits - 1, 4)
    header.write(width - 1, widthBits)
    header.write(height - 1, heightBits)
    header.write(0, 6) // 64×64 superblocks, no intra filters, super-resolution, CDEF or restoration.
    header.write(0, 1) // 8-bit samples.
    header.write(1, 1) // Monochrome.
    header.write(1, 1) // Explicit SDR color description.
    header.write(ColorPrimaries, 8)
    header.write(TransferCharacteristics, 8)
    header.write(MatrixCoefficients, 8)
    header.write(1, 1) // Full range.
    header.write(0, 1) // No film grain.
    header.write(1, 1) // Trailing one bit.
    header.align()
    return #move header.bytes
}

func frameHeader(width, height: u32)->Array!{u8}
{
    var header: HeaderBits
    header.write(1, 1) // Disable entropy probability adaptation.
    header.write(1, 1) // Allow palette prediction.
    header.write(0, 1) // The intra frame determines integer motion implicitly.
    header.write(0, 1) // Render size equals frame size.
    header.write(0, 1) // No intra block copy.
    header.write(1, 1) // Uniform tile spacing.
    if width > 64
    {
        header.write(0, 1) // One tile column.
    }
    if height > 64
    {
        header.write(0, 1) // One tile row.
    }

    header.write(0, 8) // Base quantizer zero.
    header.write(0, 1) // No luma DC quantizer delta.
    header.write(0, 1) // No quantization matrices.
    header.write(0, 1) // No segmentation.
    header.write(0, 1) // Full transform set.
    header.align()
    return #move header.bytes
}

struct TileWriter
{
    writer:       SymbolWriter
    palettes:     Array!{Palette}
    pixels:       const [..] u8
    width:        u32
    height:       u32
    paddedWidth:  u32
    paddedHeight: u32
    bottomUp:     bool
}

impl TileWriter
{
    mtd readBlock(x, y: u32, result: [*] u8)
    {
        for row in 8
        {
            let visible = Math.min(y + cast(u32, row), .height - 1)
            let source  = (.bottomUp ? .height - 1 - visible : visible) * .width
            for col in 8
            {
                result[row * 8 + col] = .pixels[source + Math.min(x + cast(u32, col), .width - 1)]
            }
        }
    }

    mtd writeBlock(x, y: u32)
    {
        // All neighbouring leaves are 8×8. They do not select a smaller partition.
        .writer.writeSymbol(0, Partition8[0])
        let context = cast(u32, x > 0) + cast(u32, y > 0)
        .writer.writeSymbol(1, SkipCdf[context])
        .writer.writeSymbol(0, DcModeCdf)
        .writer.writeSymbol(1, PaletteModeCdf[context])

        var block: [64] u8
        .readBlock(x, y, block)
        let palette = makePalette(block)
        .writer.writeSymbol(palette.count - 2, PaletteSizeCdf)

        let blocksPerRow = .paddedWidth / 8
        let slot         = (y / 8) * blocksPerRow + x / 8
        var above, left: Palette
        // The palette cache does not cross a superblock row at the top.
        if y % 64
        {
            above = .palettes[slot - blocksPerRow]
        }
        if x
        {
            left = .palettes[slot - 1]
        }
        .writer.writePalette(&palette, &above, &left)
        .palettes[slot] = palette

        var indexes: [64] u8
        for index in 64
        {
            indexes[index] = paletteIndex(&palette, block[index])
        }
        .writer.writePaletteMap(indexes, palette.count)
    }

    mtd writePartition(x, y, size: u32)
    {
        if x >= .paddedWidth or y >= .paddedHeight
        {
            return
        }
        if size == 8
        {
            .writeBlock(x, y)
            return
        }

        let half    = size / 2
        let rows    = y + half < .paddedHeight
        let columns = x + half < .paddedWidth
        let context = 2 * cast(u32, x > 0) + cast(u32, y > 0)
        let cdf     = size == 64 ? Partition64[context] : size == 32 ? Partition32[context] : Partition16[context]
        if rows and columns
        {
            .writer.writeSymbol(3, cdf)
        }
        else if rows or columns
        {
            // At an edge, AV1 combines the infeasible partitions into a binary split choice.
            const Vertical   = [2, 3, 4, 6, 7, 9]
            const Horizontal = [1, 3, 4, 5, 6, 8]
            let merged = columns ? Vertical : Horizontal
            var probability: u32
            for index in merged
            {
                probability += cast(u32, cdf[index] - cdf[index - 1])
            }
            let edge: [2] u16 = [cast(u16, 32768 - probability), 32768]
            .writer.writeSymbol(1, edge)
        }

        .writePartition(x, y, half)
        .writePartition(x + half, y, half)
        .writePartition(x, y + half, half)
        .writePartition(x + half, y + half, half)
    }
}

func encodeAv1(width, height: u32, pixels: const [..] u8, bottomUp = false)->Array!{u8} fail
{
    if not width or not height or width > MaxDimension or height > MaxDimension or pixels.count != width * height
    {
        fail UnsupportedFormatError{"AVIF monochrome encoding requires 1 to 1024 pixels per dimension and a matching buffer"}
    }

    var tile = TileWriter{width: width, height: height, pixels: pixels, bottomUp: bottomUp,
                          paddedWidth: (width + 7) & ~7_u32, paddedHeight: (height + 7) & ~7_u32}
    tile.palettes.resize(tile.paddedWidth / 8 * (tile.paddedHeight / 8))
    for var y = 0_u32; y < height; y += 64
    {
        for var x = 0_u32; x < width; x += 64
        {
            tile.writePartition(x, y, 64)
        }
    }

    let sequence = sequenceHeader(width, height)
    var frame    = frameHeader(width, height)
    let entropy  = tile.writer.finish()
    frame.add(entropy.toSlice())
    var data: Array!{u8}
    appendObu(&data, 1, sequence.toSlice())
    appendObu(&data, 6, frame.toSlice())
    return #move data
}
