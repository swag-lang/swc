#global #[Swag.StrictSafety]

using Core

public impl Image
{
    // Converts an image to grayscale with the requested placement and returns the processor used.
    //
    // Auto and Cpu keep all modes of the eager operation. Gpu supports a full grayscale conversion
    // of straight RGBA8 and BGRA8, using the same byte weights and preserving alpha. Intermediate
    // blend factors require Cpu or Auto. On error the image is unchanged.
    mtd grayscale(factor: f32, placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where waits
    {
        if placement != .Gpu
        {
            .grayscale(factor)
            return .Cpu
        }

        if Math.saturate(factor) != 1
        {
            fail ImageProcessingError{"GPU grayscale requires a full conversion with a blend factor of at least one"}
        }

        try .checkStraightColorCompute()
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Grayscale conversion needs a hardware compute device"}
            }

            try .grayscaleGpu(borrowed)
            return .Gpu
        }

        let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
        defer Gpu.VulkanDevice.close(owned)
        try .grayscaleGpu(owned)
        return .Gpu
    }
}

private struct GrayscalePush
{
    pixels:  Gpu.Canvas.Elements!{u32}
    width:   u32
    height:  u32
    weight0: u32
    weight2: u32
}

#[Swag.Shader.Compute(8, 8)]
private func grayscaleShader(push: GrayscalePush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.width or cell.y >= push.height
    {
        return
    }

    let index = cell.y * push.width + cell.x
    let word  = push.pixels[index]
    let low   = word & 255
    let mid   = (word >> 8) & 255
    let high  = (word >> 16) & 255
    let gray  = (low * push.weight0 + mid * GrayGreenWeight + high * push.weight2) >> 8
    push.pixels[index] = (word & 0xFF00_0000_u32) | (gray * 0x0001_0101_u32)
}

internal impl Image
{
    mtd grayscaleGpu(device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        let blue = .pixelFormat == .BGRA8
        let push = GrayscalePush{width: cast(u32, .width), height: cast(u32, .height),
                                 weight0: blue ? GrayBlueWeight : GrayRedWeight, weight2: blue ? GrayRedWeight : GrayBlueWeight}
        let bind = func|push|(target: Gpu.Canvas.Elements!{u32})->GrayscalePush
        {
            var parameters = push
            parameters.pixels = target
            return parameters
        }

        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        try compute.dispatchBufferBytes(Swag.Shader.of!{GrayscalePush}(grayscaleShader), .pixels.toSlice(), bind, push.width, push.height)
    }
}
