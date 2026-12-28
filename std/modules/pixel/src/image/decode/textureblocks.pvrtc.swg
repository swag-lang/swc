//! Format: PVRTC block reconstruction.
//! Supported: First-generation PVRTC at 2 and 4 bits per pixel, with or without alpha.
//! Not supported: Second-generation PVRTC, or dimensions that are not powers of two.
//! Role: This file upscales the two low-resolution images of a PVRTC texture and mixes them.
//
#global #[Swag.StrictSafety]
#global namespace TextureBlocks

using Core, Core.Errors, Core.Math

// Marks a texel that mixes both colors and is transparent.
const PvrtcTransparent = 0x80_u8

// How the texels of a 2-bit block that store no weight get theirs.
enum PvrtcFill: u8
{
    None
    Both
    Horizontal
    Vertical
}

// Colors and weights of a texture, whose edges wrap around.
private struct PvrtcTexture
{
    colors:        Array!{Simd.U16x8}     // Two RGBA colors of each block, with five bits for color and four for alpha.
    fills:         Array!{PvrtcFill}
    weights:       Array!{u8}     // Weight of the second color of each texel, in eighths.
    width, height: u64
    blockWidth:    u64
    topDown:       bool
    opaque:        bool
}

func isPvrtc(format: Format)->bool
{
    switch format
    {
    case .PVRTC2RGB, .PVRTC2RGBA, .PVRTC4RGB, .PVRTC4RGBA: return true
    default: return false
    }
}

func pvrtcBlockWidth(format: Format)->u32 => format == .PVRTC2RGB or format == .PVRTC2RGBA ? 8 : 4

// Every image holds at least two blocks in each direction.
func pvrtcEncodedBytes(format: Format, width, height: u32)->u64
{
    let blockWidth = cast(u64, pvrtcBlockWidth(format))
    let columns    = Math.max((cast(u64, width) + blockWidth - 1) / blockWidth, 2_u64)
    let rows       = Math.max((cast(u64, height) + 3) / 4, 2_u64)
    return columns * rows * 8
}

// Blocks follow a Morton curve over the largest square, then the longer side.
func pvrtcBlockIndex!{T}(column, row, columns, rows: T)->T
{
    let side  = Math.min(columns, rows)
    var result: T
    var bit   = cast(T, 1)
    var shift = 0_u32
    while bit < side
    {
        result |= ((row & bit) << shift) | ((column & bit) << (shift + 1))
        shift  += 1
        bit    <<= 1
    }

    let rest = (columns > rows ? column : row) >> shift
    return result | (rest << (2 * shift))
}

// Two 16-bit words use different widths for their blue endpoint.
func pvrtcEndpoint(word: u32, second: bool)->Simd.U32x4
{
    #[Swag.Inline]
    func wide(value: u32)->u32 => (value << 1) | (value >> 3)

    let endpoint = second ? word >> 16 : word
    if endpoint & 0x8000
    {
        let blue = second ? endpoint & 31 : wide((endpoint >> 1) & 15)
        return cast(Simd.U32x4, [(endpoint >> 10) & 31, (endpoint >> 5) & 31, blue, 15_u32])
    }

    let lowBlue = (endpoint >> 1) & 7
    let blue = second ? wide(endpoint & 15) : (lowBlue << 2) | (lowBlue >> 1)
    return cast(Simd.U32x4, [wide((endpoint >> 8) & 15), wide((endpoint >> 4) & 15),
                            blue, ((endpoint >> 12) & 7) << 1])
}

private func pvrtcColors(word: u32)->Simd.U16x8
{
    let first  = pvrtcEndpoint(word, false)
    let second = pvrtcEndpoint(word, true)
    return cast(Simd.U16x8, [cast(u16, first[0]), cast(u16, first[1]), cast(u16, first[2]), cast(u16, first[3]),
                            cast(u16, second[0]), cast(u16, second[1]), cast(u16, second[2]), cast(u16, second[3])])
}

func pvrtcModulationWeight(selector: u32, special: bool)->u32
{
    const Weights = [0_u32, 3, 5, 8]
    const Punched = [0_u32, 4, 4 | cast(u32, PvrtcTransparent), 8]
    return special ? Punched[selector] : Weights[selector]
}

struct PvrtcModulation
{
    bits: u32
    fill: PvrtcFill
}

func pvrtc2Modulation(modulation: u32)->PvrtcModulation
{
    // The first and central stored texels share bits with the interpolation mode.
    var result = PvrtcModulation{modulation, .Both}
    if modulation & 1
    {
        result.fill = modulation & (1 << 20) ? .Vertical : .Horizontal
        result.bits = (modulation & ~(1_u32 << 20)) | ((modulation >> 1) & (1 << 20))
    }

    result.bits = (result.bits & ~1_u32) | ((result.bits >> 1) & 1)
    return result
}

func pvrtcInterpolatedWeight(fill: PvrtcFill, sides, vertical: u32)->u32
{
    switch #complete fill
    {
    case .Both:       return (sides + vertical + 2) / 4
    case .Horizontal: return (sides + 1) / 2
    case .Vertical:   return (vertical + 1) / 2
    case .None:       return 0
    }
}

func checkPvrtcShape(width, height: u32) fail
{
    if Math.countOnes(width) != 1 or Math.countOnes(height) != 1
    {
        fail UnsupportedFormatError{"PVRTC dimensions must be powers of two"}
    }
}

private impl PvrtcTexture
{
    // Reads the colors and the stored weights of one row of blocks.
    mtd readBlockRow(source: [..] const u8, row: u64)
    {
        let columns = .width / .blockWidth
        for column in columns
        {
            let block      = pvrtcBlockIndex(column, row, columns, .height / 4) * 8
            var modulation = Math.readLittleEndian!{u32}(source, block)
            let color      = Math.readLittleEndian!{u32}(source, block + 4)
            let corner     = row * 4 * .width + column * .blockWidth
            let texels     = .weights.toSlice()[corner until corner + 3 * .width + .blockWidth]
            let special    = (color & 1) != 0
            .colors[row * columns + column] = pvrtcColors(color)
            if .blockWidth == 4
            {
                for index in 16_u64
                {
                    let weight = cast(u8, pvrtcModulationWeight(modulation & 3, special))
                    texels[(index / 4) * .width + index % 4] = weight
                    modulation >>= 2
                }

                continue
            }

            if not special
            {
                for index in 32_u64
                {
                    texels[(index / 8) * .width + index % 8] = modulation & 1 ? 8 : 0
                    modulation >>= 1
                }

                .fills[row * columns + column] = .None
                continue
            }

            // Alternate texels store two-bit weights. The surrounding ones interpolate.
            let decoded = pvrtc2Modulation(modulation)
            modulation = decoded.bits
            for index in 16_u64
            {
                let y = index / 4
                texels[y * .width + (index % 4) * 2 + (y & 1)] = cast(u8, pvrtcModulationWeight(modulation & 3, false))
                modulation >>= 2
            }

            .fills[row * columns + column] = decoded.fill
        }
    }

    // Computes the weights that a row of 2-bit blocks does not store, from stored neighbors.
    mtd fillWeights(y: u64)
    {
        let last    = ((y + .height - 1) % .height) * .width
        let next    = ((y + 1) % .height) * .width
        let weights = .weights.toSlice()
        let line    = weights[y * .width until (y + 1) * .width]
        let above   = weights[last until last + .width]
        let below   = weights[next until next + .width]
        let columns = .width / 8
        for column in columns
        {
            let fill = .fills[(y / 4) * columns + column]
            if fill == .None
            {
                continue
            }

            for step in 4_u64
            {
                let x        = column * 8 + step * 2 + 1 - (y & 1)
                let sides    = cast(u32, line[(x + .width - 1) % .width]) + line[(x + 1) % .width]
                let vertical = cast(u32, above[x]) + below[x]
                line[x] = cast(u8, pvrtcInterpolatedWeight(fill, sides, vertical))
            }
        }
    }

    mtd const writeRows(output: [..] u8, first, height, width: u64)
    {
        let stride = width * 4
        for index in output.count / stride
        {
            let line = first + index
            .writeRow(output[index * stride until (index + 1) * stride], .topDown ? height - 1 - line : line, width)
        }
    }

    // Writes one row of texels. Each color sits at the center of its block.
    mtd const writeRow(target: [..] u8, y, count: u64)
    {
        const ColorLanes = cast(Simd.U16x8, [0xFFFF_u16, 0xFFFF, 0xFFFF, 0, 0xFFFF, 0xFFFF, 0xFFFF, 0])
        const AlphaLanes = cast(Simd.U16x8, [0_u16, 0, 0, 0xFFFF, 0, 0, 0, 0xFFFF])
        const Swapped    = cast(Simd.U64x2, [1_u64, 0])
        let columns = .width / .blockWidth
        let rows    = .height / 4
        let half    = .blockWidth / 2
        let top     = (y + .height - 2) % .height
        let across  = cast(u16, top % 4)
        let upper   = .colors.toSlice()[(top / 4) * columns until (top / 4 + 1) * columns]
        let lower   = .colors.toSlice()[((top / 4 + 1) % rows) * columns until ((top / 4 + 1) % rows + 1) * columns]
        let line    = .weights.toSlice()[y * .width until (y + 1) * .width]
        let wide    = .blockWidth == 8
        let forced  = .opaque ? 0xFF00_0000_u32 : 0
        var x       = 0_u64
        while x < count
        {
            let left    = (x + .width - half) % .width
            let next    = (left / .blockWidth + 1) % columns
            let start   = upper[left / .blockWidth] * (4 - across) + lower[left / .blockWidth] * across
            let finish  = upper[next] * (4 - across) + lower[next] * across
            let first   = left % .blockWidth
            let run     = Math.min(.blockWidth - first, count - x)
            var color   = start * cast(u16, .blockWidth - first) + finish * cast(u16, first)
            let weights = line[x until x + run]
            let output  = target[x * 4 until (x + run) * 4]
            for i in run
            {
                // Widen the interpolated five- and four-bit channels to bytes.
                let bytes = wide
                            ? (((color >> 2) + (color >> 7)) & ColorLanes) | (((color >> 1) + (color >> 5)) & AlphaLanes)
                            : (((color >> 1) + (color >> 6)) & ColorLanes) | ((color + (color >> 4)) & AlphaLanes)
                let weight = cast(u16, weights[i] & 15)
                let other  = 8 - weight
                let mixed  = bytes * cast(Simd.U16x8, [other, other, other, other, weight, weight, weight, weight])
                let folded = (mixed + cast #bit(Simd.U16x8, Simd.permute(cast #bit(Simd.U64x2, mixed), Swapped))) >> 3
                let texels = cast #bit(Simd.S16x8, folded)
                let pixel  = cast #bit(Simd.U32x4, Simd.packUnsigned(texels, texels))[0]
                Slice.storeAt(output, i * 4, (weights[i] & PvrtcTransparent ? pixel & 0x00FF_FFFF : pixel) | forced)
                color = color + finish - start
            }

            x += run
        }
    }
}

func decodePvrtc(image: *Image, source: [..] const u8, format: Format, sourceTopDown: bool) fail
    where lends image
{
    let width  = cast(u64, image.width)
    let height = cast(u64, image.height)
    try checkPvrtcShape(cast(u32, width), cast(u32, height))

    if source.count < pvrtcEncodedBytes(format, cast(u32, width), cast(u32, height))
    {
        fail InvalidFormatError{"block-compressed texture data is truncated"}
    }

    var texture: PvrtcTexture
    texture.blockWidth = pvrtcBlockWidth(format)
    texture.width      = Math.max(width, texture.blockWidth * 2)
    texture.height     = Math.max(height, 8_u64)

    let columns = texture.width / texture.blockWidth
    let rows    = texture.height / 4
    texture.colors.resize(columns * rows)
    texture.fills.resize(columns * rows)
    texture.weights.resize(texture.width * texture.height)
    let shared = ref texture
    texture.topDown = sourceTopDown
    texture.opaque  = format == .PVRTC2RGB or format == .PVRTC4RGB

    // Reading and filling the weights take less time than mixing the colors.
    for row in rows
    {
        shared.readBlockRow(source, row)
    }

    if texture.blockWidth == 8
    {
        for y in texture.height
        {
            shared.fillWeights(y)
        }
    }

    const MinParallelPixels = 128 * 128
    const RowsPerBatch      = 16_u64
    if width * height < MinParallelPixels or Swag.workerCount() <= 1
    {
        shared.writeRows(image.pixels.toSlice(), 0, height, width)
        return
    }

    let parts = image.storedBands(RowsPerBatch)
    parallel for |shared, parts, height, width| batch in parts.count()
    {
        shared.writeRows(parts[batch], batch * RowsPerBatch, height, width)
    }
}
