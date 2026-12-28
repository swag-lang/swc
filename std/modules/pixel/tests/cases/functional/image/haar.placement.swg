#global private

using Core, ImageStatistics

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    var submissions, dispatches: u64
    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        for dimensions in [[1_s32, 49], [49, 1], [3, 5], [19, 17], [126, 93], [256, 193]]
        {
            let input = haarPlacementInput(dimensions[0], dimensions[1], format)
            for window in [32_u32, 128]
            {
                let native = extractHaarFeatures(input, window)
                let actual = expect extractHaarFeaturesGpu(ref input, window, device)
                assertHaarPlacement(ref actual, ref native)
                submissions += 1
                dispatches += cast(u64, 2 * native.levels + 1)
            }
        }
    }

    let stats = device.stats()
    Swag.require(stats.submissions == submissions and stats.copies == submissions)
    Swag.require(stats.dispatches == dispatches)
}

#test
{
    let image = haarPlacementInput(19, 17, .BGRA8)
    let native = extractHaarFeatures(image, 32)
    let automatic = expect extractHaarFeatures(image, .Auto, 32)
    Swag.require(automatic.placement == .Cpu)
    Swag.require(Slice.equals(Slice.asBytes(native.coefficients.toSlice()), Slice.asBytes(automatic.features.coefficients.toSlice())))

    var rejected: Swag.Error
    discard catch extractHaarFeatures(image, .Gpu, 31) into rejected
    Swag.require(rejected.value() is ImageProcessingError)
    let unsupported = Image.create(9, 7, .RGBA16)
    discard catch extractHaarFeatures(unsupported, .Gpu) into rejected
    Swag.require(rejected.value() is ImageProcessingError)
}
