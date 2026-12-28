using Core

#test
{
    var source = Image.create(7, 5, .RGB8)
    let input = source.pixels.toSlice()
    for ref value, index in input
    {
        deref value = cast(u8, (index * 71 + 19) & 255)
    }

    let dimensions: [8, 2] s32 = [[13, 11], [17, 9], [9, 7], [11, 13], [8, 12], [15, 7], [12, 8], [7, 9]]
    var maps: [8] ImagePixelMap
    var width  = source.width
    var height = source.height
    for index in maps.count
    {
        maps[index] = expect nearestPixelMapOf(width, height, source.bytesPerPixel, dimensions[index, 0], dimensions[index, 1])
        width  = maps[index].width
        height = maps[index].height
    }

    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    let gpu: Gpu.IDevice = device
    let baseline = gpu.memoryStatus().heaps[0].usage
    for count in [7_u64, 8]
    {
        var reference = source
        for map in maps[until count]
        {
            reference.resize(map.width, map.height)
        }

        let before = device.stats()
        let result = expect source.rearrangedBatchGpu(maps[until count], gpu, trace: true)
        let after = device.stats()
        let readbackBytes = (reference.byteCount + 3) & ~3_u64
        // Both slot sizes are bounded by their peak parity extent.
        const InputSlot = 460_u64    // 17 × 9 × 3, rounded to 460.
        const OtherSlot = 432_u64    // 13 × 11 × 3, rounded to 432.
        Swag.require(result.deviceMemoryBytes == baseline + InputSlot + OtherSlot + readbackBytes)
        Swag.require(gpu.memoryStatus().heaps[0].usage == baseline)
        Swag.require(result.imageUploads == 2 and result.uploadedImageBytes == 108)
        Swag.require(result.downloadedBytes == readbackBytes and result.downloadedHistogramBytes == 0)
        Swag.require(after.dispatches == before.dispatches + count)
        Swag.require(after.submissions == before.submissions + 1 and after.copies == before.copies + 1)
        Swag.require(result.image.width == reference.width and result.image.height == reference.height)
        Swag.require(Slice.equals(result.image.pixels.toSlice(), reference.pixels.toSlice()))
    }
}
