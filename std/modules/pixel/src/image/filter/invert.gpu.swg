#global #[Swag.StrictSafety]

public impl Image
{
    // Inverts color channels using the requested placement and preserves alpha.
    //
    // Returns the placement that ran the operation. Auto currently uses the native CPU path.
    // Cpu and Auto use the same image formats as the eager [[Pixel.Image.invert]].
    // Gpu requires a compatible hardware adapter and valid packed pixels within the
    // compute buffer limit. Floating-point samples must be finite and in [0, 1], with
    // premultiplied color samples at most alpha. Float GPU execution requires strict
    // 32-bit shader controls. Colors match the native result within one binary16 step
    // or 1e-6 absolute in binary32. Alpha is preserved bit for bit.
    // A supplied device is borrowed until the operation returns. With no device,
    // Gpu opens and closes one for this operation.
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
        if not .isValid() or .byteCount > ImageMapStorageBytes or
           (.pixelFormat.isFloat() and .byteCount > ImageMapStorageBytes - 4)
        {
            fail ImageProcessingError{"GPU image inversion needs valid packed pixels within the compute buffer limit"}
        }
    }

    internal mtd invertGpu(device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        let packedColor = .pixelFormat == .RGBA8 or .pixelFormat == .BGRA8
        if not (packedColor and .alphaMode == .Straight and .width <= 8 * 65535 and .height <= 8 * 65535)
        {
            try .invertPackedGpu(device)
            return
        }

        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        let width  = cast(u32, .width)
        let height = cast(u32, .height)
        let bind = func|width, height|(pixels: Gpu.Canvas.Elements!{u32})->InvertImagePush => {pixels, width, height}
        try compute.dispatchBufferBytes(Swag.shaderOf(invertImageShader, InvertImagePush), .pixels.toSlice(), bind, width, height)
    }
}
