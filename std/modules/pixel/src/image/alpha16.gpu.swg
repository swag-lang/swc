#global #[Swag.StrictSafety]

using Core

private const WideAlphaMask = 0xFFFF_u32

internal enum PackedAlpha16Operation: u32
{
    Associate
    Unassociate
    Replace
}

private struct PackedAlpha16Push
{
    pixels:                    Gpu.Canvas.Elements!{u32}
    normalized:                Gpu.Canvas.ConstElements!{f32}
    count, width, gray:        u32
    operation:                 PackedAlpha16Operation
    replacementCode:           u32
    replacement:               f32
}

private func convertAlphaChannel16(sample: f32, divisor: u32, multiplier: f32)->f32
{
    let logical = divisor == 0 ? sample : cast #bit(f32, divideFiniteFloatBits(cast #bit(u32, sample), divisor))
    return logical * multiplier
}

#[Swag.Shader.Compute(8, 8), Swag.Shader.StrictFloat32]
private func packedAlpha16Shader(push: PackedAlpha16Push)
{
    let cell = Swag.Shader.globalInvocationId()
    let index = cell.y * push.width + cell.x
    if cell.x >= push.width or index >= push.count
    {
        return
    }

    // One invocation owns the whole GrayAlpha16 word or both RGBA16 words.
    let gray   = push.gray != 0
    let at     = gray ? index : 2 * index
    let first  = push.pixels[at]
    let second = gray ? first : push.pixels[at + 1]
    let alpha  = second >> 16
    let replacesAlpha = push.operation == .Replace
    let outputAlpha   = replacesAlpha ? push.replacementCode : alpha
    var red, green, blue: u32
    if alpha != 0 and outputAlpha != 0
    {
        let coverage = push.normalized[alpha]
        let associates = push.operation == .Associate
        let divisor = associates ? 0_u32 : cast #bit(u32, coverage)
        let multiplier = replacesAlpha ? push.replacement : (associates ? coverage : 1.0_f32)
        let firstChannel = convertAlphaChannel16(push.normalized[first & WideAlphaMask], divisor, multiplier)
        if gray
        {
            // The native GrayAlpha16 writer applies luminance to the converted channels.
            red = quantizePackedNormalized(pixelLuminance({firstChannel, firstChannel, firstChannel}), WideAlphaMask)
        }
        else
        {
            red   = quantizePackedNormalized(firstChannel, WideAlphaMask)
            green = quantizePackedNormalized(convertAlphaChannel16(push.normalized[first >> 16], divisor, multiplier), WideAlphaMask)
            blue  = quantizePackedNormalized(convertAlphaChannel16(push.normalized[second & WideAlphaMask], divisor, multiplier), WideAlphaMask)
        }
    }

    if gray
    {
        push.pixels[at] = red | (outputAlpha << 16)
    }
    else
    {
        push.pixels[at]     = red | (green << 16)
        push.pixels[at + 1] = blue | (outputAlpha << 16)
    }
}

internal func supportsPremultipliedAlpha16Gpu(device: Gpu.IDevice)->bool
{
    let features = device.features()
    return features.float32Rte and features.float32DenormPreserve and features.float32SignedZeroInfNanPreserve
}

internal impl Image
{
    mtd const hasPackedAlpha16()->bool => .pixelFormat == .GrayAlpha16 or .pixelFormat == .RGBA16

    mtd transformPackedAlpha16Gpu(operation: PackedAlpha16Operation, device: Gpu.IDevice, replacement: u8 = 0) fail
        where lends me
        where waits
    {
        if not supportsPremultipliedAlpha16Gpu(device)
        {
            fail ImageProcessingError{"GPU 16-bit alpha association needs strict 32-bit floating-point controls"}
        }

        let count = cast(u32, .byteCount / .bytesPerPixel)
        let width = Math.min(count, 4096_u32)
        let height = (count + width - 1) / width
        var push = PackedAlpha16Push{count: count, width: width, operation: operation,
                                      gray: .pixelFormat == .GrayAlpha16 ? 1 : 0,
                                      replacementCode: cast(u32, replacement) * 257,
                                      replacement: cast(f32, replacement) / 255.0}

        var lookup: ImageComputeBuffer
        defer if lookup.handle.id { releaseImageComputeBuffer(device, lookup) }
        if operation != .Replace or replacement != 0
        {
            lookup = try uploadPackedNormalizedLookup(device, 16)
            push.normalized = try Gpu.Canvas.ConstElements!{f32}.fromDescriptor(lookup.descriptor)
        }

        let bind = func|push|(target: Gpu.Canvas.Elements!{u32})->PackedAlpha16Push
        {
            var parameters = push
            parameters.pixels = target
            return parameters
        }

        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        try compute.dispatchBufferBytes(Swag.Shader.of!{PackedAlpha16Push}(packedAlpha16Shader),
                                        .pixels.toSlice(), bind, width, height)
    }
}
