#global #[Swag.StrictSafety]
#global private

using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    Swag.require(supportsWideColorHistogram(device))
    expect verifyWideHistogramDevice(device)
}

#test
{
    let input = wideHistogramInput(.RGBA16, 17, 11)
    let options = ImageHistogramOptions{region: {-2, 1, 11.5, 13}, thresholds: {0.15, 0.81}}
    let expected = input.histogram(options)
    for placement in [Swag.ComputePlacement.Cpu, .Auto]
    {
        let result = expect input.histogram(options, placement)
        Swag.require(result.placement == .Cpu)
        assertHistogramsMatch(ref result.histogram, ref expected)
    }

    var accumulated = input.histogram({})
    let original = accumulated
    let associated = input.convertedAlphaTo(.Premultiplied)
    requireError(try accumulated.add(ref associated, {}, .Gpu), ImageProcessingError)
    let otherFormat = wideHistogramInput(.RGB16, 17, 11)
    requireError(try accumulated.add(ref otherFormat, {}, .Gpu), ImageProcessingError)
    assertHistogramsMatch(ref accumulated, ref original)
}
