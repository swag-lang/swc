#global #[Swag.StrictSafety]

using Core

public impl Image
{
    // Sets alpha using the requested placement and returns the processor that ran the operation.
    //
    // Gpu requires a straight RGBA8 or BGRA8 image and a hardware compute device. A borrowed
    // device stays open. On failure the original pixels and metadata are preserved.
    mtd setAlpha(value: u8, placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where waits
    {
        if placement != .Gpu
        {
            .setAlpha(value)
            return .Cpu
        }

        try .setChannelOnHardware(.Alpha, .Color, value, device)
        return .Gpu
    }

    // Writes the selected channels using the requested placement and returns the processor used.
    //
    // Cpu and Auto use the eager implementation. Gpu supports straight RGBA8 and BGRA8 and uses
    // the same format-specific rounding as the CPU when computing MeanRGB. Alpha and unselected
    // channels retain their previous bytes unless selected by `mode`.
    mtd setChannel(mode: ChannelMode, value: ChannelValueMode, color: u8, placement: Swag.ComputePlacement,
                   device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where waits
    {
        if placement != .Gpu
        {
            .setChannel(mode, value, color)
            return .Cpu
        }

        try .setChannelOnHardware(mode, value, color, device)
        return .Gpu
    }
}

private struct SetChannelsPush
{
    pixels:   Gpu.Canvas.Elements!{u32}
    width:    u32
    height:   u32
    mask:     u32
    color:    u32
    source:   Image.ChannelValueMode
    meanBias: u32
}

#[Swag.Shader.Compute(8, 8)]
private func setChannelsShader(push: SetChannelsPush)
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

    var sample = push.color
    switch push.source
    {
    case .MinRGB:  sample = Math.min(low, mid, high)
    case .MaxRGB:  sample = Math.max(low, mid, high)
    case .MeanRGB: sample = (low + mid + high + push.meanBias) / 3
    case .Alpha:   sample = word >> 24
    default:       break
    }

    let repeated = sample * 0x0101_0101_u32
    push.pixels[index] = (word & ~push.mask) | (repeated & push.mask)
}

impl Image
{
    private mtd setChannelOnHardware(mode: ChannelMode, value: ChannelValueMode, color: u8, device: maybe *Gpu.VulkanDevice) fail
        where lends me
        where waits
    {
        try .checkStraightColorCompute()
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Changing image channels needs a hardware compute device"}
            }

            try .setChannelGpu(mode, value, color, borrowed)
            return
        }

        let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
        defer Gpu.VulkanDevice.close(owned)
        try .setChannelGpu(mode, value, color, owned)
    }

    internal mtd setChannelGpu(mode: ChannelMode, value: ChannelValueMode, color: u8, device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        let blueFirst = .pixelFormat == .BGRA8
        var mask: u32
        if mode & .Red
        {
            mask |= blueFirst ? 0x00FF_0000_u32 : 0x0000_00FF_u32
        }
        if mode & .Green
        {
            mask |= 0x0000_FF00_u32
        }
        if mode & .Blue
        {
            mask |= blueFirst ? 0x0000_00FF_u32 : 0x00FF_0000_u32
        }
        if mode & .Alpha
        {
            mask |= 0xFF00_0000_u32
        }

        // The eager BGRA8 branch truncates the byte mean. The RGBA8 branch writes the
        // rounded logical pixel. A three-byte mean never lies halfway between byte values.
        let push = SetChannelsPush{width: cast(u32, .width), height: cast(u32, .height), mask: mask, color: color,
                                   source: value, meanBias: blueFirst ? 0_u32 : 1_u32}
        let bind = func|push|(target: Gpu.Canvas.Elements!{u32})->SetChannelsPush
        {
            var parameters = push
            parameters.pixels = target
            return parameters
        }

        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        try compute.dispatchBufferBytes(Swag.Shader.of!{SetChannelsPush}(setChannelsShader), .pixels.toSlice(), bind, push.width, push.height)
    }
}
