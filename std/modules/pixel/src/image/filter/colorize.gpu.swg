#global #[Swag.StrictSafety]

using Core

private const ColorizePaletteWords = 256_u32
private const ColorizeBlendWords   = 256_u32 * 256 / 4

private struct ColorizeImagePush
{
    pixels:        Gpu.Canvas.Elements!{u32}
    table:         Gpu.Canvas.ConstElements!{u32}
    width, height: u32
    blend:         u32
}

#[Swag.Shader.Compute(8, 8)]
private func colorizeImageShader(push: ColorizeImagePush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.width or cell.y >= push.height
    {
        return
    }

    let index = cell.y * push.width + cell.x
    let pixel = push.pixels[index]
    let lightness = colorizeByteLightness(pixel & 255, (pixel >> 8) & 255, (pixel >> 16) & 255)
    let target = push.table[lightness]
    var color = pixel & 0xFF000000_u32
    if push.blend == 0
    {
        color |= target
    }
    else
    {
        for channel in 3_u32
        {
            let shift = channel * 8
            let sample = (pixel >> shift) & 255
            let targetByte = (target >> shift) & 255
            let entry = targetByte * 256 + sample
            let packed = push.table[ColorizePaletteWords + entry / 4]
            let mixed = (packed >> (8 * (entry % 4))) & 255
            color |= mixed << shift
        }
    }

    push.pixels[index] = color
}

private func packColorizeTable(palette: *const ColorizePalette, strength: f32)->Array!{u32}
{
    let words = strength == 1.0 ? ColorizePaletteWords : ColorizePaletteWords + ColorizeBlendWords
    var result: #returntype
    result.resize(words)
    for lightness in ColorizePaletteWords
    {
        result[lightness] = cast(u32, palette.colors[lightness, 0]) |
                            (cast(u32, palette.colors[lightness, 1]) << 8) |
                            (cast(u32, palette.colors[lightness, 2]) << 16)
    }

    // Fractional strength uses the same native interpolation and byte conversion
    // for every original/target byte pair. The shader needs integer lookups only.
    if strength != 1.0
    {
        for target in 256_u32
        {
            for group in 64_u32
            {
                var packed: u32
                for lane in 4_u32
                {
                    let sample = cast(u8, group * 4 + lane)
                    let mixed = colorizeBlendByte(sample, cast(u8, target), strength)
                    packed |= cast(u32, mixed) << (lane * 8)
                }
                result[ColorizePaletteWords + target * 64 + group] = packed
            }
        }
    }
    return #move result
}

public impl Image
{
    // Colorizes pixels and returns the compute placement used.
    //
    // Cpu and Auto use the eager implementation. Gpu accepts finite parameters and straight
    // RGBA8 and BGRA8. Hue, saturation and strength are clamped to [0, 1] as in the eager call.
    // The CPU and GPU use the same palette and byte rounding. Alpha is unchanged.
    // If supplied, the hardware compute device is borrowed for this call. Failure leaves
    // the previous pixels intact.
    mtd colorize(hue, saturation: f32, placement: Swag.ComputePlacement, strength: f32 = 1.0,
                 device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where waits
    {
        if placement != .Gpu
        {
            .colorize(hue, saturation, strength)
            return .Cpu
        }

        try .checkColorizeCompute(hue, saturation, strength)
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Image colorization needs a hardware compute device"}
            }
            try .colorizeOnDevice(hue, saturation, strength, borrowed)
        }
        else
        {
            let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
            defer Gpu.VulkanDevice.close(owned)
            try .colorizeOnDevice(hue, saturation, strength, owned)
        }
        return .Gpu
    }
}

impl Image
{
    private mtd const checkColorizeCompute(hue, saturation, strength: f32) fail
    {
        try .checkStraightColorCompute()
        if not (Math.isFinite(hue) and Math.isFinite(saturation) and Math.isFinite(strength))
        {
            fail ImageProcessingError{"GPU colorization needs finite hue, saturation and strength"}
        }
    }

    internal mtd colorizeByteGpu(hue, saturation, strength: f32, device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        try .checkColorizeCompute(hue, saturation, strength)
        try .colorizeOnDevice(hue, saturation, strength, device)
    }

    private mtd colorizeOnDevice(hue, saturation, strength: f32, device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        let amount = Math.saturate(strength)
        let palette = makeColorizePalette(Math.saturate(hue), Math.saturate(saturation), .pixelFormat == .BGRA8)
        let packed = packColorizeTable(ref palette, amount)
        let table = try createImageComputeBuffer(device, packed.count * 4, Slice.asBytes(packed.toSlice()))
        defer releaseImageComputeBuffer(device, table)

        let readTable = try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(table.descriptor)
        let width  = cast(u32, .width)
        let height = cast(u32, .height)
        let blend  = amount == 1.0 ? 0_u32 : 1_u32
        let bind = func|readTable, width, height, blend|(pixels: Gpu.Canvas.Elements!{u32})->ColorizeImagePush
        {
            return {pixels, readTable, width, height, blend}
        }

        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        try compute.dispatchBufferBytes(Swag.Shader.of!{ColorizeImagePush}(colorizeImageShader), .pixels.toSlice(), bind, width, height)
    }
}
