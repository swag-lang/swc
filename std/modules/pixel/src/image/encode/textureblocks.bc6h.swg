#global #[Swag.StrictSafety]

using Core, Core.Math.Simd

// The BC6H fit, shared by the processor encoder and the compute shader so that both write the
// same blocks: one subset of sixteen colors between the two ends of the block's range.

// The monotonic integer representation of a finite half value is convenient for fitting HDR endpoints.
internal func bc6hSample(bits: u32, signed: u32)->s32
{
    var magnitude = bits & 0x7FFF
    if magnitude > 0x7C00
    {
        return 0
    }
    magnitude = Swag.min(magnitude, 0x7BFF)
    if bits & 0x8000 != 0
    {
        return signed != 0 ? -cast(s32, magnitude) : 0
    }
    return cast(s32, magnitude)
}

internal func bc6hQuantize(value: s32, signed: u32)->s32
{
    let maximum = signed != 0 ? 511 : 1023
    let magnitude = (Swag.abs(value) * maximum + 15871) / 31743
    return value < 0 ? -magnitude : magnitude
}

internal func bc6hExpand(value: s32, signed: u32)->s32
{
    let magnitude = Swag.abs(value)
    if magnitude == 0
    {
        return 0
    }
    var expanded = 0_s32
    if signed != 0
    {
        expanded = magnitude >= 511 ? 32767 : ((magnitude << 15) + 16384) >> 9
        expanded = (expanded * 31) >> 5
    }
    else
    {
        expanded = magnitude >= 1023 ? 65535 : ((magnitude << 16) + 32768) >> 10
        expanded = (expanded * 31) >> 6
    }
    return value < 0 ? -expanded : expanded
}

// Express half values on a shared per-channel scale without floating-point rounding.
internal func bc6hLinearCode(value: s32, scaleExponent: s32)->s32
{
    let bits     = Swag.abs(value)
    let exponent = bits >> 10
    let mantissa = (bits & 1023) + (exponent != 0 ? 1024 : 0)
    let shift    = Swag.min(31, scaleExponent - Swag.max(1, exponent))
    let result   = mantissa >> shift
    return value < 0 ? -result : result
}

// Writes the block of `texels`, sixteen samples of [[bc6hSample]] in rows from the top, into
// `bits`. The samples are rescaled in place.
internal func fitBc6hTexels(texels: *[16] S32x4, signed: u32, bits: *BlockWriter)
{
    var minimum: S32x4 = [31743, 31743, 31743, 0]
    var maximum: S32x4 = [-31743, -31743, -31743, 0]
    for i in 16_u32
    {
        minimum = Swag.min(minimum, (deref texels)[i])
        maximum = Swag.max(maximum, (deref texels)[i])
    }

    var low, high: S32x4
    var expandedLow, expandedHigh: S32x4
    for channel in 3_u32
    {
        low[channel]          = bc6hQuantize(minimum[channel], signed)
        high[channel]         = bc6hQuantize(maximum[channel], signed)
        expandedLow[channel]  = bc6hExpand(low[channel], signed)
        expandedHigh[channel] = bc6hExpand(high[channel], signed)
    }

    var exponent: S32x4
    for channel in 3_u32
    {
        let sourceMax   = Swag.max(Swag.abs(minimum[channel]), Swag.abs(maximum[channel]))
        let endpointMax = Swag.max(Swag.abs(expandedLow[channel]), Swag.abs(expandedHigh[channel]))
        exponent[channel] = Swag.max(1, Swag.max(sourceMax, endpointMax) >> 10) + 2
    }

    for i in 16_u32
    {
        for channel in 3_u32
        {
            (deref texels)[i][channel] = bc6hLinearCode((deref texels)[i][channel], exponent[channel]) + 512
        }
    }

    var indices: [16] u32
    var best:    [16] s32
    for i in 16_u32
    {
        best[i] = Swag.S32.Max
    }

    for index in 16_u32
    {
        let weight = Mode6Weights[index]
        var color: S32x4
        for channel in 3_u32
        {
            let a = expandedLow[channel]
            let b = expandedHigh[channel]
            color[channel] = bc6hLinearCode((a * (64 - weight) + b * weight + 32) >> 6, exponent[channel]) + 512
        }

        for i in 16_u32
        {
            let delta = (deref texels)[i] - color
            let error = delta.x * delta.x + delta.y * delta.y + delta.z * delta.z
            if error < best[i]
            {
                best[i]    = error
                indices[i] = index
            }
        }
    }

    if indices[0] >= 8
    {
        let temp = low
        low = high
        high = temp
        for i in 16_u32
        {
            indices[i] = 15 - indices[i]
        }
    }
    bits.put(3, 5)
    for channel in 3_u32
    {
        bits.put(cast #wrap(u32, low[channel]) & 1023, 10)
    }
    for channel in 3_u32
    {
        bits.put(cast #wrap(u32, high[channel]) & 1023, 10)
    }
    for i in 16_u32
    {
        bits.put(indices[i], i == 0 ? 3 : 4)
    }
}

// Encodes `image`, in RGBAF16, into the BC6H blocks of `output`, the first row of blocks at the
// top. Texels past the right or bottom edge repeat the last column or row.
internal func encodeBc6hBlocks(image: *const Image, output: [..] u8, signed: bool)
    where lends output
{
    let width   = cast(u32, image.width)
    let height  = cast(u32, image.height)
    let columns = (width + 3) / 4
    let samples = cast([..] const u8, image.pixels.toSlice())
    let stride  = cast(u64, image.rowStride)
    let lines   = Swag.partsOf(output, cast(u64, columns) * 16)
    let mode    = signed ? 1_u32 : 0_u32
    parallel for |const lines, samples, stride, width, height, columns, mode| row in lines.count()
    {
        let line = lines[row]
        for column in columns
        {
            var texels: [16] S32x4
            for i in 16_u32
            {
                let x      = Swag.min(column * 4 + i % 4, width - 1)
                let y      = Swag.min(cast(u32, row) * 4 + i / 4, height - 1)
                let source = cast(u64, height - 1 - y) * stride + cast(u64, x) * 8
                let red    = bc6hSample(Slice.loadAt!{u16}(samples, source), mode)
                let green  = bc6hSample(Slice.loadAt!{u16}(samples, source + 2), mode)
                let blue   = bc6hSample(Slice.loadAt!{u16}(samples, source + 4), mode)
                texels[i] = [red, green, blue, 0]
            }

            var bits: BlockWriter
            fitBc6hTexels(ref texels, mode, ref bits)
            let target = line[cast(u64, column) * 16 to][until 16]
            for i in 16_u32
            {
                target[i] = cast(u8, (bits.words[i / 4] >> ((i % 4) * 8)) & 255)
            }
        }
    }
}
