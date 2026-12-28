#global #[Swag.StrictSafety]

using Core

internal func createStraightAlphaComputeBuffer(device: Gpu.IDevice)->ImageComputeBuffer fail
{
    let data = Slice.asBytes(PackedPixel.StraightAlpha8Table)
    return try createImageComputeBuffer(device, data.count, data)
}

private struct AssociateAlphaPush
{
    pixels:        Gpu.Canvas.Elements!{u32}
    width, height: u32
    table:         u32
}

internal func convertAlphaByte(sample, alpha: u32, table: u32)->u32
{
    if table == 0
    {
        return (sample * alpha + 127) / 255
    }
    let index = alpha * 256 + sample
    let values = Swag.Shader.readBuffer!{u32}(0, 2, table)
    #[Swag.Trusted("Two byte samples address the uploaded 256 by 256 table")]
    {
        return (values[index / 4] >> (8 * (index % 4))) & 255
    }
}

#[Swag.Shader.Compute(8, 8)]
private func convertAlphaImageShader(push: AssociateAlphaPush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.width or cell.y >= push.height
    {
        return
    }
    let index = cell.y * push.width + cell.x
    let pixel = push.pixels[index]
    let alpha = pixel >> 24
    let first  = convertAlphaByte(pixel & 255, alpha, push.table)
    let second = convertAlphaByte((pixel >> 8) & 255, alpha, push.table)
    let third  = convertAlphaByte((pixel >> 16) & 255, alpha, push.table)
    push.pixels[index] = first | (second << 8) | (third << 16) | (alpha << 24)
}

public impl Image
{
    // Converts alpha association and returns the processor used. Gpu accepts RGBA8 and BGRA8.
    // The alpha sample is preserved. A GPU error leaves the encoding and samples unchanged.
    mtd convertAlphaTo(newMode: AlphaMode, placement: Swag.ComputePlacement,
                       device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where waits
    {
        if placement != .Gpu
        {
            .convertAlphaTo(newMode)
            return .Cpu
        }
        try .checkAlphaGpu()
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Alpha conversion needs a hardware compute device"}
            }
            try .convertPackedAlpha(newMode, borrowed)
        }
        else
        {
            let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
            defer Gpu.VulkanDevice.close(owned)
            try .convertPackedAlpha(newMode, owned)
        }
        return .Gpu
    }

    // Returns a copy with the requested alpha association and the processor used.
    mtd const convertedAlphaTo(newMode: AlphaMode, placement: Swag.ComputePlacement,
                                device: maybe *Gpu.VulkanDevice = null)->struct { image: Image, placement: Swag.ComputePlacement } fail
        where waits
    {
        if placement == .Gpu
        {
            try .checkAlphaGpu()
        }
        var image = deref me
        let actual = try image.convertAlphaTo(newMode, placement, device)
        return {#move image, actual}
    }
}

impl Image
{
    internal mtd const checkAlphaGpu() fail
    {
        try .checkPixelMapCompute()
        if (.pixelFormat != .RGBA8 and .pixelFormat != .BGRA8) or .width > 8 * 65535 or .height > 8 * 65535
        {
            fail ImageProcessingError{"GPU alpha conversion needs RGBA8 or BGRA8 within the compute extent"}
        }
    }

    internal mtd convertAlphaGpu(newMode: AlphaMode, device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        try .checkAlphaGpu()
        try .convertPackedAlpha(newMode, device)
    }

    private mtd convertPackedAlpha(newMode: AlphaMode, device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        if newMode == .alphaMode
        {
            return
        }

        var table: ImageComputeBuffer
        defer if table.handle.id { releaseImageComputeBuffer(device, table) }
        if newMode == .Straight
        {
            table = try createStraightAlphaComputeBuffer(device)
        }
        let width  = cast(u32, .width)
        let height = cast(u32, .height)
        let index  = table.descriptor.index
        let bind = func|width, height, index|(pixels: Gpu.Canvas.Elements!{u32})->AssociateAlphaPush => {pixels, width, height, index}
        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        try compute.dispatchBufferBytes(Swag.Shader.of!{AssociateAlphaPush}(convertAlphaImageShader), .pixels.toSlice(), bind, width, height)
        .alphaMode = newMode
    }
}
