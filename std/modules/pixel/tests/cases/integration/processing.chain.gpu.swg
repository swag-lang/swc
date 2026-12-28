#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

func checkResidentVulkanChain(requireHardware: bool)
{
    let device = expect Gpu.VulkanDevice.open({requireHardwareCompute: requireHardware, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)

    let input = colorTableInput(.RGBA8)
    let crop  = expect input.cropPixelMap(2, 1, 12, 7)
    let grid  = expect nearestPixelMapOf(crop.width, crop.height, input.bytesPerPixel, 19, 11)
    let table = imageGammaColorTable(2.2)
    let options = ByteHistogramTestOptions[1]
    let actual = expect input.rearrangedBatchGpu([crop, grid], device, ref table, ref options)

    var reference = input.cropped(2, 1, 12, 7)
    reference.resize(19, 11, .Nearest)
    reference.gamma(2.2)
    Swag.require(actual.image.width == reference.width and actual.image.height == reference.height)
    Swag.require(Slice.equals(actual.image.pixels.toSlice(), reference.pixels.toSlice()))
    Swag.require(actual.imageUploads == 1 and actual.uploadedImageBytes == input.byteCount)
    Swag.require(actual.uploadedTableBytes == 256 and actual.downloadedBytes == reference.byteCount)
    let histogram = reference.histogram(options)
    assertHistogramsMatch(ref actual.histogram, ref histogram)
    Swag.require(actual.uploadedHistogramStateBytes == 8192 + 5128 and actual.downloadedHistogramBytes == 5128)
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}


#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    checkResidentVulkanChain(true)
}

// This separate path also runs with a software Vulkan implementation.
#[Swag.TestTag("integration.image.compute.vulkan")]
#test
{
    checkResidentVulkanChain(false)
}
