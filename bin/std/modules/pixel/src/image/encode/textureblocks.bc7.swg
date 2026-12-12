//! Format: BC7 block compression.
//! Supported: RGBA8 images, every block written in mode 6.
//! Role: This file fits one BC7 block per four-by-four texels, for textures cooked for a GPU.
//
// Mode 6 holds one line of RGBA colors per block: two endpoints of seven bits per channel and a
// parity bit each, and a four-bit index per texel into sixteen colors interpolated between them.
// The line starts along the principal axis of the texels, its ends at their extreme projections;
// least squares then refit the endpoints to the chosen indices while that lowers the error.

#global namespace TextureBlocks

using Core, Core.Math

// BC7 interpolation weights of four-bit indices, out of 64.
const Bc7EncodeWeights: [16] s32 = [0, 4, 9, 13, 17, 21, 26, 30, 34, 38, 43, 47, 51, 55, 60, 64]

// The endpoints and indices of one mode 6 block, and their squared error over its texels.
struct Bc7Fit
{
    low:     [4] s32     // Seven-bit channels of the first endpoint.
    high:    [4] s32     // Seven-bit channels of the second endpoint.
    lowBit:  s32         // Parity bit of the first endpoint.
    highBit: s32         // Parity bit of the second endpoint.
    indices: [16] s32
    error:   s64
}

// Quantizes an RGBA endpoint to seven bits per channel and a parity bit, choosing the bit that
// lands closest, or `forcedBit` when it is zero or one; returns the channels and the bit.
func quantizeBc7Endpoint(value: [4] f32, forcedBit: s32, channels: *[4] s32)->s32
{
    var best      = Swag.F32.Max
    var bestBit   = 0
    var candidate: [4] s32
    for bit in 2 where forcedBit < 0 or bit == forcedBit
    {
        var error = 0_f32
        for channel in 4
        {
            let code = Math.clamp(cast(s32, Math.round((value[channel] - cast(f32, bit)) / 2)), 0, 127)
            candidate[channel] = code
            let delta = cast(f32, code * 2 + bit) - value[channel]
            error += delta * delta
        }

        if error < best
        {
            best    = error
            bestBit = bit
            deref channels = candidate
        }
    }

    return bestBit
}

// Chooses the index of each texel for the endpoints of `fit`, and its error.
func indexBc7Texels(fit: *Bc7Fit, texels: [64] s32)
{
    var low, high: [4] s32
    for channel in 4
    {
        low[channel]  = fit.low[channel] * 2 + fit.lowBit
        high[channel] = fit.high[channel] * 2 + fit.highBit
    }

    var palette: [64] s32
    for index in 16
    {
        let weight = Bc7EncodeWeights[index]
        for channel in 4
        {
            palette[index * 4 + channel] = ((64 - weight) * low[channel] + weight * high[channel] + 32) >> 6
        }
    }

    var direction: [4] s32
    var length = 0
    for channel in 4
    {
        direction[channel] = high[channel] - low[channel]
        length += direction[channel] * direction[channel]
    }

    fit.error = 0
    for texel in 16
    {
        // The projection on the line gives the nearest index within one; its neighbours decide.
        var guess = 0
        if length
        {
            var dot = 0
            for channel in 4
            {
                dot += (texels[texel * 4 + channel] - low[channel]) * direction[channel]
            }

            guess = Math.clamp(cast(s32, Math.round(cast(f32, dot) * 15 / cast(f32, length))), 0, 15)
        }

        var bestIndex = guess
        var bestError = Swag.S32.Max
        for index in Math.max(guess - 1, 0) to Math.min(guess + 1, 15)
        {
            var error = 0
            for channel in 4
            {
                let delta = palette[index * 4 + channel] - texels[texel * 4 + channel]
                error += delta * delta
            }

            if error < bestError
            {
                bestError = error
                bestIndex = index
            }
        }

        fit.indices[texel] = bestIndex
        fit.error += bestError
    }
}

// Fits one mode 6 block to sixteen RGBA8 texels, given as packed words with red lowest, and
// writes it to `target`.
func encodeBc7Block(pixels: [16] u32, target: [*] u8)
{
    var texels: [64] s32
    var mean:   [4] f32
    var alphas: u32
    for texel in 16
    {
        for channel in 4
        {
            let value = cast(s32, (pixels[texel] >> (channel * 8)) & 0xFF)
            texels[texel * 4 + channel] = value
            mean[channel] += cast(f32, value)
        }

        switch texels[texel * 4 + 3]
        {
        case 255: alphas |= 2
        case 0:   alphas |= 1
        default:  alphas |= 4
        }
    }

    // An opaque block keeps alpha 255 and a transparent one alpha 0 exactly: the parity bit of
    // both endpoints is the low bit of that alpha.
    let forcedBit = alphas == 2 ? 1 : (alphas == 1 ? 0 : -1)

    for channel in 4
    {
        mean[channel] /= 16
    }

    // The principal axis, by power iteration on the covariance, from the widest channel range.
    var covariance: [16] f32
    var lowest:     [4] s32 = [255, 255, 255, 255]
    var highest:    [4] s32
    for texel in 16
    {
        for row in 4
        {
            let centered = cast(f32, texels[texel * 4 + row]) - mean[row]
            lowest[row]  = Math.min(lowest[row], texels[texel * 4 + row])
            highest[row] = Math.max(highest[row], texels[texel * 4 + row])
            for column in 4
            {
                covariance[row * 4 + column] += centered * (cast(f32, texels[texel * 4 + column]) - mean[column])
            }
        }
    }

    var axis: [4] f32
    for channel in 4
    {
        axis[channel] = cast(f32, highest[channel] - lowest[channel])
    }

    for 6
    {
        var next: [4] f32
        var size = 0_f32
        for row in 4
        {
            for column in 4
            {
                next[row] += covariance[row * 4 + column] * axis[column]
            }

            size = Math.max(size, Math.abs(next[row]))
        }

        if size <= 0
        {
            break
        }

        for channel in 4
        {
            axis[channel] = next[channel] / size
        }
    }

    var norm = 0_f32
    for channel in 4
    {
        norm += axis[channel] * axis[channel]
    }

    // The ends of the line are the extreme projections of the texels on the axis.
    var low, high: [4] f32 = mean
    if norm > 0
    {
        var first = Swag.F32.Max
        var last  = -Swag.F32.Max
        for texel in 16
        {
            var t = 0_f32
            for channel in 4
            {
                t += (cast(f32, texels[texel * 4 + channel]) - mean[channel]) * axis[channel]
            }

            first = Math.min(first, t / norm)
            last  = Math.max(last, t / norm)
        }

        for channel in 4
        {
            low[channel]  = Math.clamp(mean[channel] + first * axis[channel], 0, 255)
            high[channel] = Math.clamp(mean[channel] + last * axis[channel], 0, 255)
        }
    }

    var fit: Bc7Fit
    fit.lowBit  = quantizeBc7Endpoint(low, forcedBit, ref fit.low)
    fit.highBit = quantizeBc7Endpoint(high, forcedBit, ref fit.high)
    indexBc7Texels(ref fit, texels)

    // Refit the endpoints to the indices by least squares while the error falls.
    for 2
    {
        if fit.error == 0
        {
            break
        }

        var aa, ab, bb: f32
        var ax, bx: [4] f32
        for texel in 16
        {
            let b = cast(f32, Bc7EncodeWeights[fit.indices[texel]]) / 64
            let a = 1 - b
            aa += a * a
            ab += a * b
            bb += b * b
            for channel in 4
            {
                let value = cast(f32, texels[texel * 4 + channel])
                ax[channel] += a * value
                bx[channel] += b * value
            }
        }

        let determinant = aa * bb - ab * ab
        if Math.abs(determinant) < 1e-6
        {
            break
        }

        for channel in 4
        {
            low[channel]  = Math.clamp((ax[channel] * bb - bx[channel] * ab) / determinant, 0, 255)
            high[channel] = Math.clamp((bx[channel] * aa - ax[channel] * ab) / determinant, 0, 255)
        }

        var refit: Bc7Fit
        refit.lowBit  = quantizeBc7Endpoint(low, forcedBit, ref refit.low)
        refit.highBit = quantizeBc7Endpoint(high, forcedBit, ref refit.high)
        indexBc7Texels(ref refit, texels)
        if refit.error >= fit.error
        {
            break
        }

        fit = refit
    }

    // The first index has no high bit: mirror the line when it would need one.
    if fit.indices[0] >= 8
    {
        swap(ref fit.low, ref fit.high)
        swap(ref fit.lowBit, ref fit.highBit)
        for texel in 16
        {
            fit.indices[texel] = 15 - fit.indices[texel]
        }
    }

    writeBc7Mode6(fit, target)
}

// Packs a mode 6 block: the mode bit, the endpoints channel by channel, the parity bits, then
// the indices, the first one on three bits.
func writeBc7Mode6(fit: Bc7Fit, target: [*] u8)
{
    var bits:     [2] u64
    var position = 0_u32
    #[Swag.Inline]
    func put(bits: *[2] u64, position: *u32, value: u64, count: u32)
    {
        for bit in count
        {
            let at = deref position + bit
            (deref bits)[at >> 6] |= ((value >> bit) & 1) << (at & 63)
        }

        deref position += count
    }

    put(ref bits, ref position, 1_u64 << 6, 7)
    for channel in 4
    {
        put(ref bits, ref position, cast(u64, fit.low[channel]), 7)
        put(ref bits, ref position, cast(u64, fit.high[channel]), 7)
    }

    put(ref bits, ref position, cast(u64, fit.lowBit), 1)
    put(ref bits, ref position, cast(u64, fit.highBit), 1)
    for texel in 16
    {
        put(ref bits, ref position, cast(u64, fit.indices[texel]), texel == 0 ? 3 : 4)
    }

    for byte in 8
    {
        target[byte]     = cast(u8, (bits[0] >> (byte * 8)) & 0xFF)
        target[byte + 8] = cast(u8, (bits[1] >> (byte * 8)) & 0xFF)
    }
}

// Writes the BC7 blocks of an RGBA8 image into `output`, the first row of blocks at the top of
// the image: [[Pixel.Image]] rows are stored bottom first, so block row zero reads the last rows.
// Texels past the right or bottom edge repeat the last column or row.
func encodeBc7(image: *const Image, output: [..] u8)
{
    let width   = cast(u64, image.width)
    let height  = cast(u64, image.height)
    let columns = (width + 3) / 4
    let rows    = (height + 3) / 4
    let stride  = cast(u64, image.rowStride)
    let pixels  = image.pixels.toSlice()
    var blocks  = output
    parallel for |pixels, ref blocks, width, height, columns, stride| row in rows
    {
        var texels: [16] u32
        for column in columns
        {
            for y in 4
            {
                let top    = Math.min(row * 4 + y, height - 1)
                let source = cast([*] const u32, pixels.buffer + (height - 1 - top) * stride)
                for x in 4
                {
                    texels[y * 4 + x] = source[Math.min(column * 4 + x, width - 1)]
                }
            }

            encodeBc7Block(texels, blocks.buffer + (row * columns + column) * 16)
        }
    }
}
