#global #[Swag.StrictSafety]

using Core

private struct ByteHalfPush
{
    source:      Gpu.Canvas.ConstElements!{u32}
    target:      Gpu.Canvas.Elements!{u32}
    sourceWidth: u32
    width:       u32
    height:      u32
    straight:    u32
}

private func averageStoredBytePixels(a, b, c, d: u32)->u32
{
    // Give each byte sum sixteen bits so its carry stays in the same lane.
    const Lanes = 0x00FF00FF_u32
    let low  = (a & Lanes) + (b & Lanes) + (c & Lanes) + (d & Lanes)
    let high = ((a >> 8) & Lanes) + ((b >> 8) & Lanes) + ((c >> 8) & Lanes) + ((d >> 8) & Lanes)
    return ((low >> 2) & Lanes) | (((high >> 2) & Lanes) << 8)
}

private func averageStraightBytePixels(a, b, c, d: u32)->u32
{
    let alphaA = a >> 24
    let alphaB = b >> 24
    let alphaC = c >> 24
    let alphaD = d >> 24
    let coverage = alphaA + alphaB + alphaC + alphaD
    if coverage == 0
    {
        return 0
    }

    // Average alpha separately. Weight color by alpha before rounding any sample.
    var result = ((coverage + 2) / 4) << 24
    for channel in 3_u32
    {
        let shift = channel * 8
        let sum = ((a >> shift) & 255) * alphaA + ((b >> shift) & 255) * alphaB +
                  ((c >> shift) & 255) * alphaC + ((d >> shift) & 255) * alphaD
        result |= ((sum + coverage / 2) / coverage) << shift
    }
    return result
}

#[Swag.Shader.Compute(8, 8)]
private func halveByteImage(push: ByteHalfPush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.width or cell.y >= push.height
    {
        return
    }

    let first  = (cell.y * push.sourceWidth + cell.x) * 2
    let second = first + push.sourceWidth
    let source = push.source.items()
    let a = source[first]
    let b = source[first + 1]
    let c = source[second]
    let d = source[second + 1]
    push.target[cell.y * push.width + cell.x] = push.straight != 0 ? averageStraightBytePixels(a, b, c, d) :
                                                                  averageStoredBytePixels(a, b, c, d)
}

public impl Image
{
    // Halves the image with a 2-by-2 box filter and returns the compute placement used.
    //
    // Cpu and Auto use the eager implementation. Gpu accepts straight and premultiplied
    // RGBA8 and BGRA8. If supplied, the hardware compute device is borrowed for this call.
    // Both dimensions must be at least two. The last stored row or column of an odd extent
    // is omitted. Premultiplied samples round down, matching the CPU exactly. Straight samples
    // average color with alpha weights and can differ from the CPU by one 8-bit unit.
    // Straight alpha matches exactly away from half-byte rounding ties.
    // Failure leaves the previous image intact.
    mtd halve(placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where ends .pixels
        where ends .workingBuffer
        where waits
    {
        if placement != .Gpu
        {
            .halve()
            return .Cpu
        }

        var result = try .halvedOnHardware(device)
        .applyWorkingImage(ref result)
        return .Gpu
    }

    // Returns a halved copy and the compute placement used, with source metadata.
    // See the fallible [[Pixel.Image.halve]] overload for the precision and device contract.
    mtd const halved(placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->{image: Image, placement: Swag.ComputePlacement} fail
        where waits
    {
        if placement != .Gpu
        {
            return {.halved(), .Cpu}
        }

        var result = try .halvedOnHardware(device)
        result.metadata = .metadata
        return {#move result, .Gpu}
    }
}

impl Image
{
    private mtd const checkHalfCompute() fail
    {
        try .checkPixelMapCompute()
        if .pixelFormat != .RGBA8 and .pixelFormat != .BGRA8
        {
            fail ImageProcessingError{"GPU half-size filtering supports RGBA8 and BGRA8"}
        }
        if .width < 2 or .height < 2
        {
            fail ImageProcessingError{"GPU half-size filtering needs at least two rows and columns"}
        }
    }

    private mtd const halvedOnHardware(device: maybe *Gpu.VulkanDevice)->Image fail
        where waits
    {
        try .checkHalfCompute()
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Image half-size filtering needs a hardware compute device"}
            }
            return try .halveBytesOnDevice(borrowed)
        }

        let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
        defer Gpu.VulkanDevice.close(owned)
        return try .halveBytesOnDevice(owned)
    }

    internal mtd const halvedByteGpu(device: Gpu.IDevice)->Image fail
        where waits
    {
        try .checkHalfCompute()
        return try .halveBytesOnDevice(device)
    }

    private mtd const halveBytesOnDevice(device: Gpu.IDevice)->Image fail
        where waits
    {
        var result = .createSimilar(.width / 2, .height / 2)
        let push = ByteHalfPush{sourceWidth: cast(u32, .width), width: cast(u32, result.width), height: cast(u32, result.height),
                               straight: .alphaMode == .Straight ? 1_u32 : 0_u32}
        let bind = func|push|(source: Gpu.Canvas.ConstElements!{u32}, target: Gpu.Canvas.Elements!{u32})->ByteHalfPush
        {
            var args = push
            args.source = source
            args.target = target
            return args
        }

        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        try compute.dispatchTransformBytes(Swag.Shader.of!{ByteHalfPush}(halveByteImage), .pixels.toSlice(), result.pixels.toSlice(),
                                           bind, push.width, push.height)
        return #move result
    }
}
