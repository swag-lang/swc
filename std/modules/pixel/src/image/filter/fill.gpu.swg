#global #[Swag.StrictSafety]

using Core

private struct FillWords
{
    pattern: [4] u32
    period:  u32 = 1
}

private struct FillImagePush
{
    output: Gpu.Canvas.Elements!{u32}
    first, second, third, fourth: u32
    period:                      u32
    count:                       u32
    width:                       u32
}

#[Swag.Shader.Compute(8, 8)]
private func fillImageShader(push: FillImagePush)
{
    let cell = Swag.Shader.globalInvocationId()
    let index = cell.y * push.width + cell.x
    if cell.x < push.width and index < push.count
    {
        let phase = index % push.period
        push.output[index] = phase == 0 ? push.first : phase == 1 ? push.second : phase == 2 ? push.third : push.fourth
    }
}

public impl Image
{
    // Sets every pixel to a color and returns the processor used.
    // Cpu and Auto use the native fill. Gpu supports valid packed images and the same color
    // encoding as the native fill. Old pixel bytes stay on the host. Failure leaves them intact.
    mtd fill(color: Color, placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where waits
    {
        if placement != .Gpu
        {
            .fill(color)
            return .Cpu
        }
        try .checkPixelMapCompute()
        try .fillPackedOnHardware(.fillWords(color), device)
        return .Gpu
    }

    // Clears the stored samples to zero and returns the processor used. See [[Pixel.Image.fill]].
    mtd clear(placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where waits
    {
        if placement != .Gpu
        {
            .clear()
            return .Cpu
        }
        try .checkPixelMapCompute()
        try .fillPackedOnHardware({}, device)
        return .Gpu
    }
}

impl Image
{
    private mtd const fillWords(color: Color)->FillWords
    {
        var pixel = .createSimilar(1, 1)
        pixel.fill(color)
        let encoded = pixel.pixels.toSlice()
        let size = cast(u32, encoded.count)
        // Sizes in packed formats are 1, 2, 3, 4, 6, 8, 12 and 16 bytes.
        // Their byte patterns occupy at most four words before repeating.
        let period = size % 4 == 0 ? size / 4 : size % 2 == 0 ? size / 2 : size
        var result = FillWords{period: period}
        for word in period
        {
            for i in 4_u32
            {
                result.pattern[word] |= cast(u32, encoded[(word * 4 + i) % size]) << (8 * i)
            }
        }
        return result
    }

    private mtd fillPackedOnHardware(words: FillWords, device: maybe *Gpu.VulkanDevice) fail
        where lends me
        where waits
    {
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Image fill needs a hardware compute device"}
            }
            try .fillPackedOnDevice(words, borrowed)
            return
        }
        let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
        defer Gpu.VulkanDevice.close(owned)
        try .fillPackedOnDevice(words, owned)
    }

    internal mtd fillGpu(color: Color, device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        try .checkPixelMapCompute()
        try .fillPackedOnDevice(.fillWords(color), device)
    }

    internal mtd clearGpu(device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        try .checkPixelMapCompute()
        try .fillPackedOnDevice({}, device)
    }

    private mtd fillPackedOnDevice(words: FillWords, device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        let size = .byteCount
        let count = cast(u32, (size + 3) / 4)
        let width  = Math.min(count, 4096_u32)
        let height = (count + width - 1) / width
        let bind = func|words, count, width|(output: Gpu.Canvas.Elements!{u32})->FillImagePush
        {
            return {output, words.pattern[0], words.pattern[1], words.pattern[2], words.pattern[3], words.period, count, width}
        }
        let shader = Swag.Shader.of!{FillImagePush}(fillImageShader)
        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        if size % 4 == 0
        {
            try compute.dispatchWriteBytes(shader, .pixels.toSlice(), bind, width, height)
            return
        }
        var storage: Array!{u32}
        storage.resize(count)
        let bytes = Slice.asMutableBytes(storage.toSlice())
        try compute.dispatchWriteBytes(shader, bytes, bind, width, height)
        Slice.copy(.pixels.toSlice(), bytes[until size])
    }
}
