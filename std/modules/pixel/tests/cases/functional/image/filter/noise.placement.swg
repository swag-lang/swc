using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    if not noiseStrictSupport(device)
    {
        return
    }

    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        for size in [[1, 1], [1, 7], [9, 1], [17, 19], [91, 35]]
        {
            let input = expandTestImage(format, .Straight, size[0], size[1])
            for kind in SeededNoiseTestKinds
            {
                for seed in [1337_s32, -32771, Swag.S32.Min + 7, Swag.S32.Max]
                {
                    for frequency in [0.0_f32, cast #bit(f32, 1_u32), 0.01, 0.03125, 0.98, 1.0, 49.1875]
                    {
                        var settings = Noise.FastNoise{kind: kind, seed: seed, frequency: frequency}
                        var native = input
                        native.fillNoise(ref settings)
                        var actual = input
                        expect actual.fillByteNoiseGpu(settings, device)
                        assertByteNoiseParity(ref actual, ref native, ref input)
                    }
                }
            }
        }
    }
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    if not noiseStrictSupport(device)
    {
        return
    }

    let input = expandTestImage(.BGRA8, .Straight, 17, 19)
    for kind in SeededNoiseTestKinds
    {
        var settings = Noise.FastNoise{kind: kind, seed: -431, frequency: 0.137}
        var actual = input
        expect actual.fillByteNoiseGpu(settings, device)

        var edgeSettings = settings
        edgeSettings.frequency = 2147483520.0
        edgeSettings.octaves = 1
        let tiny = expandTestImage(.RGBA8, .Straight, 2, 1)
        var edge = tiny
        var nativeEdge = tiny
        nativeEdge.fillNoise(ref edgeSettings)
        expect edge.fillByteNoiseGpu(edgeSettings, device)
        assertByteNoiseParity(ref edge, ref nativeEdge, ref tiny)

        let thatSeed = actual
        expect actual.fillByteNoiseGpu(settings, device)
        Swag.require(Slice.equals(actual.pixels.toSlice(), thatSeed.pixels.toSlice()))
        settings.seed += 1
        expect actual.fillByteNoiseGpu(settings, device)
        Swag.require(not Slice.equals(actual.pixels.toSlice(), thatSeed.pixels.toSlice()))

        // The middle and top stored rows differ: launch coordinates are not flipped.
        for point in [[0, 0], [3, 5], [16, 18]]
        {
            let x = point[0]
            let y = point[1]
            let expected = cast(u8, Math.map(settings.sample(x, y), -1.0, 1.0, 0.0, 255.0))
            let offset = cast(u64, input.rowStride * y + x * 4)
            let delta = cast(s32, actual.pixels[offset]) - cast(s32, expected)
            Swag.require(Math.abs(delta) <= 1)
        }
    }
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    if not noiseStrictSupport(device)
    {
        return
    }

    var settings = Noise.FastNoise{kind: .ValueFractalFbm, seed: -431, frequency: 0.173,
                                   octaves: 32, lacunarity: 0.875, gain: 1}
    let input = expandTestImage(.RGBA8, .Straight, 31, 19)
    var native = input
    native.fillNoise(ref settings)
    var actual = input
    expect actual.fillByteNoiseGpu(settings, device)
    assertByteNoiseParity(ref actual, ref native, ref input)

    settings.octaves += 1
    let before = actual
    var error: Swag.Error
    discard catch actual.fillByteNoiseGpu(settings, device) into error
    Swag.require(error.value() is ImageProcessingError)
    assertRearrangedImage(ref actual, ref before)

    // The first octave fits, but the second overflows the signed lattice.
    settings.octaves = 2
    settings.frequency = 33554432.0
    settings.lacunarity = 3.0
    error = {}
    discard catch actual.fillByteNoiseGpu(settings, device) into error
    Swag.require(error.value() is ImageProcessingError)
    assertRearrangedImage(ref actual, ref before)
}

#test
{
    var settings = Noise.FastNoise{kind: .PerlinFractalBillow, seed: 351, frequency: 0.03125, gain: 1.5}
    let input = expandTestImage(.RGBA8, .Straight, 17, 19)
    var actual = input
    var error: Swag.Error
    discard catch actual.fillNoise(ref settings, .Gpu) into error
    Swag.require(error.value() is ImageProcessingError)
    assertRearrangedImage(ref actual, ref input)

    var reference = input
    reference.fillNoise(ref settings)
    let placement = expect actual.fillNoise(ref settings, .Auto)
    Swag.require(placement == .Cpu)
    assertRearrangedImage(ref actual, ref reference)

    settings.kind = .Value
    settings.frequency = cast #bit(f32, 0x7F7FFFFF_u32)
    var unchanged = input
    error = {}
    discard catch unchanged.fillNoise(ref settings, .Gpu) into error
    Swag.require(error.value() is ImageProcessingError)
    assertRearrangedImage(ref unchanged, ref input)

    settings.frequency = 0.03125
    settings.octaves = 0
    error = {}
    discard catch unchanged.fillNoise(ref settings, .Gpu) into error
    Swag.require(error.value() is ImageProcessingError)
    assertRearrangedImage(ref unchanged, ref input)
}
