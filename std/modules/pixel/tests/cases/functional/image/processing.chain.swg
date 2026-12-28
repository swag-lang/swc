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

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    let input = colorTableInput(.RGBA8)
    let crop  = expect input.cropPixelMap(2, 1, 12, 7)
    let grid  = expect nearestPixelMapOf(crop.width, crop.height, input.bytesPerPixel, 19, 11)
    let before = device.stats()
    let table = imageGammaColorTable(2.2)
    let actual = expect input.rearrangedBatchGpu([crop, grid], device, ref table)
    let after  = device.stats()

    var reference = input.cropped(2, 1, 12, 7)
    reference.resize(19, 11, .Nearest)
    reference.gamma(2.2)
    Swag.require(actual.image.width == reference.width and actual.image.height == reference.height)
    Swag.require(Slice.equals(actual.image.pixels.toSlice(), reference.pixels.toSlice()))
    Swag.require(actual.imageUploads == 1 and actual.uploadedImageBytes == input.byteCount)
    Swag.require(actual.uploadedTableBytes == 256 and actual.downloadedBytes == reference.byteCount)
    Swag.require(after.dispatches == before.dispatches + 3)
    Swag.require(after.submissions == before.submissions + 1 and after.copies == before.copies + 1)
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    let input = colorTableInput(.RGBA8)
    let crop  = expect input.cropPixelMap(2, 1, 12, 7)
    let grid  = expect nearestPixelMapOf(crop.width, crop.height, input.bytesPerPixel, 19, 11)
    let table = imageGammaColorTable(2.2)
    let options = ByteHistogramTestOptions[1]
    let before = device.stats()
    let actual = expect input.rearrangedBatchGpu([crop, grid], device, ref table, ref options)
    let after  = device.stats()

    var reference = input.cropped(2, 1, 12, 7)
    reference.resize(19, 11, .Nearest)
    reference.gamma(2.2)
    let histogram = reference.histogram(options)
    Swag.require(actual.image.width == reference.width and actual.image.height == reference.height)
    Swag.require(Slice.equals(actual.image.pixels.toSlice(), reference.pixels.toSlice()))
    assertHistogramsMatch(ref actual.histogram, ref histogram)
    Swag.require(actual.imageUploads == 1 and actual.uploadedImageBytes == input.byteCount)
    Swag.require(actual.uploadedTableBytes == 256 and actual.downloadedBytes == reference.byteCount)
    Swag.require(actual.uploadedHistogramStateBytes == 8192 + 5128 and actual.downloadedHistogramBytes == 5128)
    Swag.require(after.dispatches == before.dispatches + 4)
    Swag.require(after.submissions == before.submissions + 1 and after.copies == before.copies + 2)

    let outside = ByteHistogramTestOptions[3]
    let empty = expect input.rearrangedBatchGpu([crop, grid], device, ref table, ref outside)
    let emptyStats = reference.histogram(outside)
    assertHistogramsMatch(ref empty.histogram, ref emptyStats)
    Swag.require(empty.uploadedHistogramStateBytes == 0 and empty.downloadedHistogramBytes == 0)
}
