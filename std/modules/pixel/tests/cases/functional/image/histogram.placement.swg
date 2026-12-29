#global #[Swag.StrictSafety]
using Core

#test
{
    // Prove the integer shader bins against the native float expression for every byte triple.
    let ties = byteLumaTies()
    for red in 256_u32
    {
        for green in 256_u32
        {
            for blue in 256_u32
            {
                let rgb = PixelValue{cast(f32, red) / 255.0, cast(f32, green) / 255.0, cast(f32, blue) / 255.0, 1}
                let reference = histogramSampleIndex(pixelLuminance(rgb), 0, 255, 255)
                let numerator = byteLumaNumerator(red, green, blue)
                var bin = (numerator + 5000) / 10000
                if numerator % 10000 == 5000
                {
                    let bit = red * 256 + green
                    bin -= (ties[bit / 32] >> (bit % 32)) & 1
                }
                Swag.require(bin == reference)
            }
        }
    }
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)

    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        let input = histogramTieInput(format)
        for options in ByteHistogramTestOptions
        {
            let actual = expect input.byteHistogramGpu(options, device)
            let expected = input.histogram(options)
            assertHistogramsMatch(ref actual, ref expected)
        }
    }
}

#test
{
    let input = histogramTieInput(.RGBA8)
    let options = ByteHistogramTestOptions[1]
    let reference = input.histogram(options)
    for placement in [Swag.ComputePlacement.Cpu, .Auto]
    {
        let result = expect input.histogram(options, placement)
        Swag.require(result.placement == .Cpu)
        assertHistogramsMatch(ref result.histogram, ref reference)
    }
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    let source = colorTableInput(.BGRA8)
    let thresholds = ClippingThresholds{0.25, 0.75}
    var expected = ImageHistogram.create(source.pixelFormat, thresholds)
    var actual = ImageHistogram.create(source.pixelFormat, thresholds)
    for region in [Math.Rectangle{}, {1, 2, 13, 9}, {100, 100, 7, 9}]
    {
        Swag.require(expected.add(ref source, region))
        let next = expect source.byteHistogramGpu({region: region, thresholds: thresholds}, device)
        expect actual.mergeIntegerHistogram(ref next)
    }
    assertHistogramsMatch(ref actual, ref expected)

    var cpu = ImageHistogram.create(source.pixelFormat, thresholds)
    let ran = expect cpu.add(ref source, {}, .Auto)
    Swag.require(ran.completed and ran.placement == .Cpu)
    let full = source.histogram({thresholds: thresholds})
    assertHistogramsMatch(ref cpu, ref full)
}

#test
{
    let source = Image.create(1, 1, .RGBA8, [16_u8, 63, 117, 230])
    var actual = source.histogram()
    for _ in 63
    {
        let previous = actual
        expect actual.mergeIntegerHistogram(ref previous)
    }
    Swag.require(actual.pixelCount == 0x8000000000000000_u64)
    let before = actual
    var failure: Swag.Error
    catch actual.mergeIntegerHistogram(ref before) into failure
    Swag.require(failure.value() is ImageProcessingError)
    assertHistogramsMatch(ref actual, ref before)
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyPackedHistogram(device)
}
