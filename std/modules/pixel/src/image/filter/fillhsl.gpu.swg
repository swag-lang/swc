#global #[Swag.StrictSafety]

using Core

private struct HslColumnBytes
{
    first, end: u32
}

private struct HslAxisPush
{
    row, column: Gpu.Canvas.ConstElements!{u32}
    pixels:      Gpu.Canvas.Elements!{u32}
    width:       u32
    pixelBytes:  u32
    bytes:       u32
    gridWidth:   u32
    vertical:    HslColumnBytes
}

#[Swag.Shader.Compute(8, 8)]
private func fillHslAxes(push: HslAxisPush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.gridWidth
    {
        return
    }

    let word   = cell.y * push.gridWidth + cell.x
    let offset = word * 4
    if offset >= push.bytes
    {
        return
    }

    if push.pixelBytes % 4 == 0
    {
        let pixel   = offset / push.pixelBytes
        let channel = offset % push.pixelBytes
        if channel >= push.vertical.end or channel + 4 <= push.vertical.first
        {
            push.pixels[word] = push.row[(pixel % push.width * push.pixelBytes + channel) / 4]
            return
        }
        if channel >= push.vertical.first and channel + 4 <= push.vertical.end
        {
            push.pixels[word] = push.column[(pixel / push.width * push.pixelBytes + channel) / 4]
            return
        }
    }

    // Packed rows and pixels can end inside a word. Assemble each output word once.
    var result: u32
    for lane in 4_u32
    {
        let at = offset + lane
        if at >= push.bytes
        {
            break
        }

        let pixel   = at / push.pixelBytes
        let channel = at % push.pixelBytes
        var sample: u32
        if channel >= push.vertical.first and channel < push.vertical.end
        {
            let from = pixel / push.width * push.pixelBytes + channel
            sample = (push.column[from / 4] >> (8 * (from % 4))) & 255
        }
        else
        {
            let from = pixel % push.width * push.pixelBytes + channel
            sample = (push.row[from / 4] >> (8 * (from % 4))) & 255
        }
        result |= sample << (8 * lane)
    }
    push.pixels[word] = result
}

public impl Image
{
    // Fills a color-selection gradient and returns the compute placement used.
    //
    // Cpu and Auto use the eager implementation. Gpu supports the six one-axis HSL modes
    // in all packed formats, and the GreenBlue, RedBlue and RedGreen planes in non-grayscale
    // packed formats. These modes use native encoded samples and match the CPU exactly.
    // The device is borrowed when supplied. Failure preserves the previous samples.
    mtd fillHsl(fillType: FillHslType, placement: Swag.ComputePlacement, color: Color = Color.fromArgb(Argb.White),
                device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where waits
    {
        if placement != .Gpu
        {
            .fillHsl(fillType, color)
            return .Cpu
        }

        let vertical = try .hslColumnBytes(fillType)
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Image color gradients need a hardware compute device"}
            }
            try .fillHslAxesOnDevice(fillType, color, vertical, borrowed)
        }
        else
        {
            let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
            defer Gpu.VulkanDevice.close(owned)
            try .fillHslAxesOnDevice(fillType, color, vertical, owned)
        }
        return .Gpu
    }
}

impl Image
{
    private mtd const hslColumnBytes(fillType: FillHslType)->HslColumnBytes fail
    {
        try .checkPixelMapCompute()
        switch #complete fillType
        {
        case .HueHorz, .SaturationHorz, .LightnessHorz:
            return {}
        case .HueVert, .SaturationVert, .LightnessVert:
            return {first: 0, end: .bytesPerPixel}
        case .GreenBlue, .RedBlue, .RedGreen:
            if .pixelFormat.isGrayscale()
            {
                fail ImageProcessingError{"GPU RGB gradients need independent color channels"}
            }

            let blueFirst = .pixelFormat == .BGRA8 or .pixelFormat == .BGR8
            let channel = fillType == .RedGreen ? 1_u32 : blueFirst ? 0_u32 : 2_u32
            let sampleBytes = cast(u32, .pixelFormat.bitDepth()) / 8
            let first = channel * sampleBytes
            return {first: first, end: first + sampleBytes}
        case .HueSaturation, .HueLightness, .SaturationLightness:
            fail ImageProcessingError{"This two-axis HSL gradient needs CPU placement"}
        }
    }

    internal mtd fillHslAxesGpu(fillType: FillHslType, color: Color, device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        let vertical = try .hslColumnBytes(fillType)
        try .fillHslAxesOnDevice(fillType, color, vertical, device)
    }

    private mtd const makeHslStrip(fillType: FillHslType, color: Color, width, height: s32,
                                   device: Gpu.IDevice)->ImageComputeBuffer fail
    {
        var strip = .createSimilar(width, height)
        strip.clear()
        strip.fillHsl(fillType, color)
        strip.pixels.resize((strip.byteCount + 3) & ~3_u64)
        return try createImageComputeBuffer(device, strip.pixels.count, strip.pixels.toSlice())
    }

    private mtd fillHslAxesOnDevice(fillType: FillHslType, color: Color, vertical: HslColumnBytes, device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        let words = cast(u32, (.byteCount + 3) / 4)
        var push = HslAxisPush{width: cast(u32, .width), pixelBytes: .bytesPerPixel,
                               bytes: cast(u32, .byteCount), gridWidth: Math.min(words, 4096_u32),
                               vertical: vertical}
        var horizontalData, verticalData: ImageComputeBuffer
        defer if horizontalData.handle.id { releaseImageComputeBuffer(device, horizontalData) }
        defer if verticalData.handle.id { releaseImageComputeBuffer(device, verticalData) }
        if vertical.first != 0 or vertical.end != .bytesPerPixel
        {
            horizontalData = try .makeHslStrip(fillType, color, .width, 1, device)
            push.row = try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(horizontalData.descriptor)
        }
        if vertical.first < vertical.end
        {
            verticalData = try .makeHslStrip(fillType, color, 1, .height, device)
            push.column = try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(verticalData.descriptor)
        }

        let rows = (words + push.gridWidth - 1) / push.gridWidth
        let bind = func|ref push|(pixels: Gpu.Canvas.Elements!{u32})->HslAxisPush
        {
            var args = push
            args.pixels = pixels
            return args
        }

        try .writePackedCompute(Swag.Shader.of!{HslAxisPush}(fillHslAxes), bind, push.gridWidth, rows, device)
    }
}
