//! Plans and prepares bounded JPEG 2000 encoding tiles.
#global #[Swag.StrictSafety]
#global namespace Jp2

using Core, Core.Errors

// Euclidean norms of the separable 9/7 synthesis impulse responses. Each level
// expands the previous one with the low-pass synthesis filter from Annex F.
private const LowLowNorm: [11] f32 = [1.0, 1.9659073, 4.1224100, 8.4167442, 16.935572, 33.924927,
                                      67.877165, 135.76805, 271.54296, 543.08936, 1086.1804]
private const AxisNorm: [11] f32 = [1.0, 1.0112865, 1.9968125, 4.1833673, 8.5341155, 17.166726,
                                    34.385202, 68.796663, 137.60651, 275.21962, 550.44255]
private const DiagonalNorm: [11] f32 = [1.0, 0.5202180, 0.9672158, 2.0792556, 4.3004823, 8.6867239,
                                        17.418849, 34.860786, 69.733172, 139.47215, 278.94721]

internal struct QuantizationSpec
{
    encoded:     u16
    inverseStep: f32
}

internal struct WritePlan
{
    width, height:  u32
    channels, precision, levels, tileSide: u32
    tilesX, tilesY: u32
    swapped:        bool
    lossyColors:    u32
    quantization:   [31] QuantizationSpec
}

private func integerPrecision(format: PixelFormat)->u32 fail
{
    switch format
    {
    case .Gray8, .GrayAlpha8, .RGB8, .BGR8, .RGBA8, .BGRA8: return 8
    case .Gray16, .GrayAlpha16, .RGB16, .RGBA16: return 16
    default: fail UnsupportedFormatError{"JPEG 2000 encoder needs packed 8-bit or 16-bit integers"}
    }
}

private func quantizationSpec(precision, gain: u32, step: f32)->QuantizationSpec
{
    // T.800 Annex E represents each step with an eleven-bit fractional mantissa.
    let bits     = cast #bit(u32, step)
    let power    = cast(s32, (bits >> 23) & 255) - 127
    let exponent = cast(u32, cast(s32, precision + gain) - power)
    let fraction = (bits >> 12) & 2047
    let actual   = cast #bit(f32, bits & 0xFFFF_F000)
    return {cast(u16, (exponent << 11) | fraction), 1.0 / actual}
}

internal func makeWritePlan(image: *const Image, options: EncodeOptions)->WritePlan fail
{
    if options.tileSide < 64 or options.tileSide > 1024 or (options.tileSide & (options.tileSide - 1))
    {
        fail BadParameterError{"JPEG 2000 tile side must be a power of two between 64 and 1024"}
    }

    let p      = try integerPrecision(image.pixelFormat)
    let width  = cast(u32, image.width)
    let height = cast(u32, image.height)
    let tile   = options.tileSide
    let tilesX = (width + tile - 1) / tile
    let tilesY = (height + tile - 1) / tile
    if cast(u64, tilesX) * tilesY > Swag.U16.Max
    {
        fail UnsupportedFormatError{"JPEG 2000 image needs more than 65,535 tiles"}
    }

    let shortest    = Math.min(Math.min(width, height), tile)
    let levels      = Math.min(options.maximumLevels, 31 - Math.leadingZeros(shortest))
    let swapped     = image.pixelFormat == .BGR8 or image.pixelFormat == .BGRA8
    let channels    = image.pixelFormat.bitsPerPixel() / p
    let lossy       = options.compression == .Lossy
    let lossyColors = lossy ? (channels <= 2 ? 1_u32 : 3_u32) : 0_u32
    var result      = WritePlan{width, height, channels, p, levels, tile, tilesX, tilesY, swapped, lossyColors}
    if lossy
    {
        if not options.quality or options.quality > 100
        {
            fail BadParameterError{"lossy JPEG 2000 quality must be between 1 and 100"}
        }

        let scale = cast(f32, 1_u32 << (p - 8))
        let step  = scale * 0.25 * Math.pow(2.0_f32, cast(f32, 100 - options.quality) / 12.0)
        result.quantization[0] = quantizationSpec(p, 0, step / LowLowNorm[levels])
        for resolution in levels
        {
            let index = 1 + resolution * 3
            let depth = levels - resolution
            result.quantization[index]     = quantizationSpec(p, 1, step / AxisNorm[depth])
            result.quantization[index + 1] = result.quantization[index]
            result.quantization[index + 2] = quantizationSpec(p, 2, step / DiagonalNorm[depth])
        }
    }

    return result
}

#[Swag.Inline]
private func centeredTileSample!{T}(row: [..] const u8, sample: u64, middle: s32)->s32
{
    return cast(s32, Slice.loadAt!{T}(row, sample * #sizeof(T))) - middle
}

internal func loadTile!{T, Lossy: bool}(image: *const Image, plan: *const WritePlan, left, top, width, height: u32)->[4] Array!{s32}
{
    let count    = cast(u64, width) * height
    let channels = plan.channels
    let middle   = 1_s32 << (plan.precision - 1)
    var result: #returntype
    for c in channels
    {
        discard result[c].emplaceInitSlice(count)
    }

    let stride   = cast(u64, image.rowStride)
    let data     = image.pixels.toSlice()
    let rowBytes = cast(u64, width) * channels * #sizeof(T)
    for y in height
    {
        let rowOffset = cast(u64, plan.height - 1 - top - y) * stride + cast(u64, left) * channels * #sizeof(T)
        let row       = data[rowOffset until rowOffset + rowBytes]
        let start     = cast(u64, y) * width
        for x in width
        {
            let at = x * channels
            let destinationIndex = start + x
            if channels >= 3
            {
                let a    = centeredTileSample!{T}(row, at, middle)
                let g    = centeredTileSample!{T}(row, at + 1, middle)
                let b    = centeredTileSample!{T}(row, at + 2, middle)
                let red  = plan.swapped ? b : a
                let blue = plan.swapped ? a : b
                #static if Lossy
                {
                    let y  = 0.299_f32 * cast(f32, red) + 0.587_f32 * cast(f32, g) + 0.114_f32 * cast(f32, blue)
                    let cb = (cast(f32, blue) - y) * (1.0_f32 / 1.772)
                    let cr = (cast(f32, red) - y) * (1.0_f32 / 1.402)
                    result[0][destinationIndex] = cast #bit(s32, y)
                    result[1][destinationIndex] = cast #bit(s32, cb)
                    result[2][destinationIndex] = cast #bit(s32, cr)
                }
                else
                {
                    result[0][destinationIndex] = (red + 2 * g + blue) >> 2
                    result[1][destinationIndex] = blue - g
                    result[2][destinationIndex] = red - g
                }

                if channels == 4
                {
                    result[3][destinationIndex] = centeredTileSample!{T}(row, at + 3, middle)
                }
            }
            else
            {
                #static if Lossy
                {
                    result[0][destinationIndex] = cast #bit(s32, cast(f32, centeredTileSample!{T}(row, at, middle)))
                }
                else
                {
                    result[0][destinationIndex] = centeredTileSample!{T}(row, at, middle)
                }

                if channels == 2
                {
                    result[1][destinationIndex] = centeredTileSample!{T}(row, at + 1, middle)
                }
            }
        }
    }

    return #move result
}

internal func transformTileComponent(plane: [..] s32, width, height, component: u32, plan: *const WritePlan)
{
    if component < plan.lossyColors
    {
        forward97(plane, width, height, plan.levels)
    }
    else
    {
        forward53(plane, width, height, plan.levels)
    }
}

internal func quantizeBand(plane: [..] s32, stride, x, y, width, height: u32, quant: QuantizationSpec)
{
    for row in height
    {
        let start   = cast(u64, y + row) * stride + x
        let samples = plane[start until start + width]
        for column in width
        {
            let coefficient = cast #bit(f32, samples[column])

            // Truncation toward zero gives the dead zone on either side of zero.
            samples[column] = cast(s32, coefficient * quant.inverseStep)
        }
    }
}
