#global private

using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    Swag.require(supportsWeightedResizeFloat(device))
    expect verifyWeightedGrayResize(device)
    let before = device.stats()
    Gpu.Diagnostics.setStorageBufferLimit(device, 2048)
    expect verifyWeightedGrayStorageLimit(device)
    Swag.require(device.stats().submissions == before.submissions and device.stats().dispatches == before.dispatches)
}

#test
{
    let source = weightedGrayInput()
    for mode in WeightedGrayModes
    {
        let reference = source.resized(19, 11, mode)
        let expectedFit = source.fittedInside(13, 14, mode)
        let expectedCover = source.covered(13, 14, mode)
        for placement in [Swag.ComputePlacement.Cpu, .Auto]
        {
            var image = source
            Swag.require((expect image.resize(19, 11, mode, placement)) == .Cpu)
            assertRearrangedImage(ref image, ref reference)
            image = source
            Swag.require((expect image.fitInside(13, 14, mode, placement)) == .Cpu)
            assertRearrangedImage(ref image, ref expectedFit)
            image = source
            Swag.require((expect image.cover(13, 14, mode, placement)) == .Cpu)
            assertRearrangedImage(ref image, ref expectedCover)
        }
    }
}

#test
{
    let source = weightedGrayInput()
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    let binds = device.stats().dispatches
    for bits in [0x3F800001_u32, 0xBF800001, 0x7FC00001, 0x7F800000, 0xFF800000]
    {
        var image = source
        let storage = image.pixels.storage()
        Slice.storeAt(image.pixels.toSlice(), 0, bits)
        const Mode = Image.ResizeMode.Bilinear
        requireError(try image.weightedResizeGpu(19, 11, Mode, device), ImageProcessingError)
        Swag.require(Slice.loadAt!{u32}(image.pixels.toSlice(), 0) == bits)
        Swag.require(image.pixels.storage() == storage)
    }

    let unsupported = Image.create(2, 1, .GrayAlphaF32)
    requireError(try unsupported.checkWeightedResizeFormat(), ImageProcessingError)
    Swag.require(device.stats().dispatches == binds)

    // Single-float intermediate storage is one quarter of the older four-lane layout.
    Swag.require(validWeightedResizeExtent(1024, 4096, 4096, 1, 4, 4))
    Swag.require(not validWeightedResizeExtent(1024, 4096, 4096, 1, 4))
}
