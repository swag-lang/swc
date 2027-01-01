#global #[Swag.StrictSafety]

using Core

// Keep signed image pixel indices and the descriptor range portable across Vulkan devices.
internal const ImageMapStorageBytes = 128_u64 * 1024 * 1024

// A requested image operation cannot run with the chosen placement.
public struct ImageProcessingError
{
    public using base: Swag.BaseError     // Error message and source location.
}

internal struct ImageComputeBuffer
{
    handle:     Gpu.BufferHandle
    descriptor: Gpu.Descriptor
}

internal func createImageComputeBuffer(device: Gpu.IDevice, size: u64, data: [..] const u8 = [],
                                       usage: Gpu.BufferUsage = .Storage | .CopySource, memory: Gpu.MemoryKind = .Device)->ImageComputeBuffer fail
{
    let handle = try device.createBuffer({size: size, usage: usage, memory: memory}, data)
    defer #fail device.destroyBuffer(handle)
    let descriptor = try device.createBufferDescriptor(handle, 0, size)
    return {handle, descriptor}
}

internal func releaseImageComputeBuffer(device: Gpu.IDevice, buffer: ImageComputeBuffer)
{
    device.destroyDescriptor(buffer.descriptor)
    device.destroyBuffer(buffer.handle)
}

// Uploads the packed source without copying the complete image into padded host memory.
internal func uploadPackedComputeSource(device: Gpu.IDevice, source: [..] const u8)->ImageComputeBuffer fail
{
    let aligned = source.count & ~3_u64
    let input = try createImageComputeBuffer(device, (source.count + 3) & ~3_u64, source[until aligned], .Storage)
    defer #fail releaseImageComputeBuffer(device, input)
    if aligned < source.count
    {
        var tail: [4] u8
        Slice.copy(tail[until source.count - aligned], source[aligned to])
        try device.writeBuffer(input.handle, aligned, tail)
    }
    return input
}

// Read one color from a tightly packed three-byte image, including a pixel
// shared by two source words. The upload pads only the final storage word.
internal func readPackedRgb24(source: Gpu.Canvas.ConstElements!{u32}, pixel: u32)->u32
{
    let address = pixel * 3
    let word = address / 4
    let shift = (address % 4) * 8
    var color = source[word] >> shift
    if shift > 8
    {
        color |= source[word + 1] << (32 - shift)
    }
    return color & 0x00FF_FFFF_u32
}

// Four RGB pixels share three words. The caller owns all the words in its group.
internal func writePackedRgbGroup(target: Gpu.Canvas.Elements!{u32}, group, remaining: u32, colors: [4] u32)
{
    var output = target
    let word = group * 3
    output[word] = colors[0] | (colors[1] << 24)
    if remaining >= 2
    {
        output[word + 1] = (colors[1] >> 8) | (colors[2] << 16)
    }
    if remaining >= 3
    {
        output[word + 2] = (colors[2] >> 16) | (colors[3] << 8)
    }
}

internal func quantizePackedNormalized(value: f32, maximum: u32)->u32
{
    let scaled = Math.saturate(value) * cast(f32, maximum)
    let whole  = cast(u32, scaled)
    // The CPU's positive half ties round up. Compare the fraction directly so
    // values just below a tie cannot cross it in an extra floating-point addition.
    return whole + (scaled - cast(f32, whole) >= 0.5 ? 1_u32 : 0_u32)
}

// Use the native normalized values so a driver's division precision cannot
// shift a sample near an output quantization boundary.
internal func uploadPackedNormalizedLookup(device: Gpu.IDevice, bits: u32)->ImageComputeBuffer fail
{
    let count = 1_u32 << bits
    let divisor = cast(f32, count - 1)
    var normalized: Array!{f32}
    normalized.resize(count)
    for ref value, index in normalized
    {
        deref value = cast(f32, index) / divisor
    }
    let bytes = Slice.asBytes(normalized.toSlice())
    return try createImageComputeBuffer(device, bytes.count, bytes)
}

// Normalize the hidden bit of a nonzero, finite binary32 magnitude, including subnormals.
private func unpackFloatSignificand(magnitude: u32)->struct { significand: u32, exponent: s32 }
{
    let exponent = magnitude >> 23
    let bits = magnitude & 0x7FFFFF
    if exponent != 0
    {
        return {bits | 0x800000, cast(s32, exponent) - 127}
    }
    let shift = Swag.leadingZeros(bits) - 8
    return {bits << shift, -126 - cast(s32, shift)}
}

// Computes the round-to-nearest-even quotient for a finite numerator and positive finite divisor.
internal func divideFiniteFloatBits(numerator, divisor: u32)->u32
{
    let sign = numerator & 0x80000000
    let magnitude = numerator & 0x7FFFFFFF
    if magnitude == 0
    {
        return sign
    }

    var left = unpackFloatSignificand(magnitude)
    let right = unpackFloatSignificand(divisor)
    var exponent = left.exponent - right.exponent
    if left.significand < right.significand
    {
        left.significand <<= 1
        exponent -= 1
    }

    if exponent > 127
    {
        return sign | 0x7F800000
    }
    if exponent < -150
    {
        return sign
    }
    if exponent == -150
    {
        // Exactly half the smallest subnormal rounds to signed zero.
        return sign | (left.significand == right.significand ? 0_u32 : 1_u32)
    }

    // Consume up to eight quotient bits per step. The remainder is below 2^24.
    var fraction = cast(u32, exponent < -126 ? exponent + 149 : 23)
    var quotient = 1_u32
    var remainder = left.significand - right.significand
    while fraction != 0
    {
        let step = fraction < 8 ? fraction : 8_u32
        let scaled = remainder << step
        let next = scaled / right.significand
        remainder = scaled - next * right.significand
        quotient = (quotient << step) | next
        fraction -= step
    }
    let twice = 2 * remainder
    if twice > right.significand or (twice == right.significand and (quotient & 1) != 0)
    {
        quotient += 1
    }

    // A significand carry rounds into the next exponent, including the first normal value.
    return sign | (exponent < -126 ? quotient : (cast(u32, exponent + 126) << 23) + quotient)
}

#[Swag.Inline]
internal func logicalGrayscaleLuminance(red, green, blue: f32)->f32
    => red * 0.2126 + green * 0.7152 + blue * 0.0722

impl Image
{
    internal mtd const checkPixelMapCompute() fail
    {
        if not .isValid() or .byteCount > ImageMapStorageBytes
        {
            fail ImageProcessingError{"GPU image processing needs valid packed pixels within the compute buffer limit"}
        }
    }

    internal mtd writePackedCompute!{P}(shader: *const Swag.Shader.Code, bind: func||(Gpu.Canvas.Elements!{u32})->P,
                                   width, height: u32, device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        let bytes = .pixels.toSlice()
        if bytes.count % 4 == 0
        {
            try compute.dispatchWriteBytes(shader, bytes, bind, width, height)
            return
        }

        var padded: Array!{u32}
        padded.resize((bytes.count + 3) / 4)
        let result = Slice.asMutableBytes(padded.toSlice())
        try compute.dispatchWriteBytes(shader, result, bind, width, height)
        Slice.copy(bytes, result[until bytes.count])
    }
}
