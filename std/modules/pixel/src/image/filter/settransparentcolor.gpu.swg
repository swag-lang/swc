#global #[Swag.StrictSafety]

private struct TransparentColorPush
{
    pixels:        Gpu.Canvas.Elements!{u32}
    width, height: u32
    replacement:   u32
    straightTable: u32
}

#[Swag.Shader.Compute(8, 8)]
private func setTransparentColorShader(push: TransparentColorPush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.width or cell.y >= push.height
    {
        return
    }

    let index = cell.y * push.width + cell.x
    let pixel = push.pixels[index]
    let alpha = pixel >> 24
    if alpha == 0
    {
        push.pixels[index] = push.replacement
    }
    else if push.straightTable != 0 and alpha != 255
    {
        let first = convertAlphaByte(pixel & 255, alpha, push.straightTable)
        let green = convertAlphaByte((pixel >> 8) & 255, alpha, push.straightTable)
        let third = convertAlphaByte((pixel >> 16) & 255, alpha, push.straightTable)
        push.pixels[index] = first | (green << 8) | (third << 16) | (alpha << 24)
    }
}

public impl Image
{
    // Replaces fully transparent pixel colors and returns the compute placement used.
    //
    // Cpu and Auto use the eager implementation. Gpu accepts RGBA8 and BGRA8 in either
    // alpha association. It uses the native straight-alpha conversion and preserves each
    // alpha byte. If supplied, the hardware compute device is borrowed for this call.
    // Success sets the alpha association to Straight. Failure preserves the input pixels and
    // alpha association.
    mtd setTransparentColor(color: Color, placement: Swag.ComputePlacement,
                             device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where waits
    {
        if placement != .Gpu
        {
            .setTransparentColor(color)
            return .Cpu
        }

        try .checkAlphaGpu()
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Assigning transparent colors needs a hardware compute device"}
            }
            try .setTransparentColorOnDevice(color, borrowed)
        }
        else
        {
            let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
            defer Gpu.VulkanDevice.close(owned)
            try .setTransparentColorOnDevice(color, owned)
        }
        return .Gpu
    }
}

impl Image
{
    internal mtd setTransparentColorGpu(color: Color, device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        try .checkAlphaGpu()
        try .setTransparentColorOnDevice(color, device)
    }

    private mtd setTransparentColorOnDevice(color: Color, device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        var table: ImageComputeBuffer
        defer if table.handle.id { releaseImageComputeBuffer(device, table) }
        if .alphaMode == .Premultiplied
        {
            table = try createStraightAlphaComputeBuffer(device)
        }

        let push = TransparentColorPush{width: cast(u32, .width), height: cast(u32, .height),
                                        replacement: .transparentColorWord(color), straightTable: table.descriptor.index}
        let bind = func|push|(pixels: Gpu.Canvas.Elements!{u32})->TransparentColorPush
        {
            var args = push
            args.pixels = pixels
            return args
        }

        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        try compute.dispatchBufferBytes(Swag.Shader.of!{TransparentColorPush}(setTransparentColorShader),
                                        .pixels.toSlice(), bind, push.width, push.height)
        .alphaMode = .Straight
    }
}
