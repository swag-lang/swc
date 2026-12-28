#global #[Swag.StrictSafety]

public impl Image
{
    // Inverts color channels using the requested placement and preserves alpha.
    //
    // Returns the placement that ran the operation. Auto currently uses the native CPU path.
    // Cpu and Auto use the same image formats as the eager [[Pixel.Image.invert]].
    // Gpu requires a compatible hardware adapter and a valid, straight RGBA8 or BGRA8 image
    // within the compute buffer and grid limits. A supplied device is borrowed until the
    // operation returns. With no device, Gpu opens and closes one for this operation.
    // If Gpu fails, the image retains its original pixels and metadata.
    mtd invert(placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where waits
    {
        if placement != .Gpu
        {
            .invert()
            return .Cpu
        }

        try .checkInvertGpu()
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Image inversion needs a hardware compute device"}
            }
            try .invertGpu(borrowed)
        }
        else
        {
            let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
            defer Gpu.VulkanDevice.close(owned)
            try .invertGpu(owned)
        }
        return .Gpu
    }
}

// A requested image operation cannot run with the chosen placement.
public struct ImageProcessingError
{
    public using base: Swag.BaseError     // Error message and source location.
}

private struct InvertImagePush
{
    pixels: Gpu.Canvas.Elements!{u32}
    width:  u32
    height: u32
}

#[Swag.Shader.Compute(8, 8)]
private func invertImageShader(push: InvertImagePush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.width or cell.y >= push.height
    {
        return
    }

    let index = cell.y * push.width + cell.x
    push.pixels[index] ^= InvertColorMask
}

impl Image
{
    private mtd const checkInvertGpu() fail
    {
        if not .isValid()
        {
            fail ImageProcessingError{"Image inversion needs valid packed pixels"}
        }
        if .alphaMode != .Straight or (.pixelFormat != .RGBA8 and .pixelFormat != .BGRA8)
        {
            fail ImageProcessingError{"GPU image inversion supports straight RGBA8 and BGRA8"}
        }

        // Stay within Vulkan's guaranteed minimum storage range and dispatch dimensions.
        if .byteCount > 128_u64 * 1024 * 1024 or .width > 8 * 65535 or .height > 8 * 65535
        {
            fail ImageProcessingError{"Image inversion exceeds the supported compute extent"}
        }
    }

    internal mtd invertGpu(device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        let width  = cast(u32, .width)
        let height = cast(u32, .height)
        let bind = func|width, height|(pixels: Gpu.Canvas.Elements!{u32})->InvertImagePush => {pixels, width, height}
        try compute.dispatchBufferBytes(Swag.shaderOf(invertImageShader, InvertImagePush), .pixels.toSlice(), bind, width, height)
    }
}
