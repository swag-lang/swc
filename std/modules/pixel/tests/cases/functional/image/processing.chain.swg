using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)

    let input = colorTableInput(.RGBA8)
    let crop = expect input.cropPixelMap(2, 1, 12, 7)
    let cropped = expect input.rearrangedGpu(crop, device)
    let grid = expect cropped.nearestPixelMap(19, 11)
    var actual = expect cropped.rearrangedGpu(grid, device)
    expect actual.gammaGpu(2.2, device)
    let histogram = expect actual.byteHistogramGpu({}, device)

    var reference = input.cropped(2, 1, 12, 7)
    reference.resize(19, 11, .Nearest)
    reference.gamma(2.2)
    let expectedHistogram = reference.histogram()
    Swag.require(actual.width == reference.width and actual.height == reference.height)
    Swag.require(Slice.equals(actual.pixels.toSlice(), reference.pixels.toSlice()))
    assertHistogramsMatch(ref histogram, ref expectedHistogram)
}
