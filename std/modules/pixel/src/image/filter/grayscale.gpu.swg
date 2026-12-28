#global #[Swag.StrictSafety]

using Core

public impl Image
{
    // Converts an image to grayscale with the requested placement and returns the processor used.
    //
    // Auto and Cpu keep all modes of the eager operation. Gpu supports straight RGBA8 and
    // BGRA8 with the same byte weights and unchanged alpha. A fractional blend uses a table
    // evaluated with the CPU's rounding. Failure leaves the image unchanged.
    mtd grayscale(factor: f32, placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where waits
    {
        if placement != .Gpu
        {
            .grayscale(factor)
            return .Cpu
        }

        try .checkStraightColorCompute()
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Grayscale conversion needs a hardware compute device"}
            }

            try .grayscaleGpu(borrowed, factor)
            return .Gpu
        }

        let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
        defer Gpu.VulkanDevice.close(owned)
        try .grayscaleGpu(owned, factor)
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
    table:   u32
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
    var result = gray * 0x0001_0101_u32
    if push.table != 0
    {
        let table = Swag.Shader.readBuffer!{u32}(0, 2, push.table)
        let first = gray * 256
        let a = first + low
        let b = first + mid
        let c = first + high
        let mappedLow  = (table[a / 4] >> (8 * (a % 4))) & 255
        let mappedMid  = (table[b / 4] >> (8 * (b % 4))) & 255
        let mappedHigh = (table[c / 4] >> (8 * (c % 4))) & 255
        result = mappedLow | (mappedMid << 8) | (mappedHigh << 16)
    }

    push.pixels[index] = (word & 0xFF00_0000_u32) | result
}

internal impl Image
{
    mtd grayscaleGpu(device: Gpu.IDevice, factor: f32 = 1) fail
        where lends me
        where waits
    {
        let amount = Math.saturate(factor)
        if amount == 0
        {
            return
        }

        let blue = .pixelFormat == .BGRA8
        var push = GrayscalePush{width: cast(u32, .width), height: cast(u32, .height),
                                 weight0: blue ? GrayBlueWeight : GrayRedWeight, weight2: blue ? GrayRedWeight : GrayBlueWeight}
        var tableBuffer: Gpu.BufferHandle
        var tableDescriptor: Gpu.Descriptor
        defer
        {
            if tableDescriptor.isValid()
            {
                device.destroyDescriptor(tableDescriptor)
            }
            if tableBuffer.isValid()
            {
                device.destroyBuffer(tableBuffer)
            }
        }

        if amount != 1
        {
            var data: Array!{u8}
            data.resize(256 * 256)
            for gray in 256_u32
            {
                for sample in 256_u32
                {
                    data[gray * 256 + sample] = blendPackedGray(cast(u8, sample), cast(u8, gray), amount)
                }
            }

            tableBuffer = try device.createBuffer({size: data.count, usage: .Storage}, data.toSlice())
            tableDescriptor = try device.createBufferDescriptor(tableBuffer, 0, data.count)
            push.table = tableDescriptor.index
        }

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
