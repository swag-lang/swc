#global #[Swag.StrictSafety]

using Core

private struct FillNoisePush
{
    pixels:        Gpu.Canvas.Elements!{u32}
    width, height: u32
    settings:      Noise.FastNoise
}

#[Swag.Shader.Compute(8, 8), Swag.Shader.StrictFloat32]
private func fillByteNoiseShader(push: FillNoisePush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.width or cell.y >= push.height
    {
        return
    }

    // Image.transformPixels counts x from the left and y from the bottom stored row.
    let sample = push.settings.sample(cast(f32, cell.x), cast(f32, cell.y))
    let light = cast(u32, Math.map(sample, -1.0, 1.0, 0.0, 255.0))
    let index = cell.y * push.width + cell.x
    let alpha = push.pixels[index] & 0xFF000000_u32
    push.pixels[index] = alpha | (light * 0x00010101_u32)
}

private func checkedNoiseLattice(coordinate: f64)->f32 fail
{
    if coordinate >= 2147483648.0_f64 or cast(f32, coordinate) >= 2147483648.0_f32
    {
        fail ImageProcessingError{"GPU image noise exceeds the signed lattice coordinate range"}
    }
    return cast(f32, coordinate)
}

public impl Image
{
    // Fills the colors from a seeded generator and returns the compute placement used.
    //
    // Cpu and Auto use the eager implementation. Gpu supports Perlin and Value noise and their
    // fractals on straight RGBA8 and BGRA8 with strict 32-bit floating-point controls.
    // GPU fractals accept up to 32 octaves, finite positive lacunarity and gain in [0, 1].
    // The generator samples the same bottom-up pixel coordinates with the same seed.
    // GPU colors stay within one byte of the CPU and alpha matches exactly.
    // A supplied hardware compute device is borrowed for this call. Failure preserves the pixels.
    mtd fillNoise(generator: *Noise.FastNoise, placement: Swag.ComputePlacement,
                  device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where waits
    {
        if placement != .Gpu
        {
            .fillNoise(generator)
            return .Cpu
        }

        let settings = deref generator
        try .checkNoiseCompute(settings)
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Image noise needs a hardware compute device"}
            }
            try .fillNoiseOnDevice(settings, borrowed)
        }
        else
        {
            let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
            defer Gpu.VulkanDevice.close(owned)
            try .fillNoiseOnDevice(settings, owned)
        }
        return .Gpu
    }
}

impl Image
{
    private mtd const checkNoiseCompute(settings: Noise.FastNoise) fail
    {
        try .checkStraightColorCompute()
        if settings.octaves == 0 or not (settings.lacunarity > 0 and settings.gain >= 0 and
                                         settings.frequency >= 0 and Math.isFinite(settings.frequency))
        {
            fail ImageProcessingError{"GPU image noise needs a finite nonnegative frequency and valid generator settings"}
        }

        let last = cast(f64, Math.max(.width, .height) - 1) * cast(f64, settings.frequency)
        var coordinate = try checkedNoiseLattice(last)
        if settings.kind != .Value and settings.kind != .Perlin
        {
            if settings.octaves > 32 or settings.gain > 1 or not Math.isFinite(settings.lacunarity)
            {
                fail ImageProcessingError{"GPU image noise supports up to 32 octaves, finite lacunarity and gain in [0, 1]"}
            }

            for _ in settings.octaves - 1
            {
                coordinate = try checkedNoiseLattice(cast(f64, coordinate) * cast(f64, settings.lacunarity))
            }
        }
    }

    internal mtd fillByteNoiseGpu(settings: Noise.FastNoise, device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        try .checkNoiseCompute(settings)
        try .fillNoiseOnDevice(settings, device)
    }

    private mtd fillNoiseOnDevice(settings: Noise.FastNoise, device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        let caps = device.features()
        if not (caps.float32Rte and caps.float32DenormPreserve and caps.float32SignedZeroInfNanPreserve)
        {
            fail ImageProcessingError{"GPU image noise needs strict 32-bit floating-point controls"}
        }

        let push = FillNoisePush{width: cast(u32, .width), height: cast(u32, .height), settings: settings}
        let bind = func|push|(pixels: Gpu.Canvas.Elements!{u32})->FillNoisePush
        {
            var args = push
            args.pixels = pixels
            return args
        }

        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        try compute.dispatchBufferBytes(Swag.Shader.of!{FillNoisePush}(fillByteNoiseShader), .pixels.toSlice(), bind, push.width, push.height)
    }
}
