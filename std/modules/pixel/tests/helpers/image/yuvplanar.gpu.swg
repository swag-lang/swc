using Core

func verifyPackedYuvGpu(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
{
    var luma, blue, red, alpha: [512] u8
    for i in luma.count
    {
        luma[i]  = cast #wrap(u8, 151 * i + 37)
        blue[i]  = cast #wrap(u8, 191 * i + 77)
        red[i]   = cast #wrap(u8, 229 * i + 93)
        alpha[i] = cast #wrap(u8, 177 * i + 53)
    }
    for size in [[1, 1], [3, 5], [19, 11], [16, 9]]
    {
        for layout in 3
        {
            for matrix in [YuvMatrix.Bt601, .Bt709, .Bt2020, .Identity] where matrix != .Identity or layout == 0
            {
                for studio in [false, true]
                {
                    var view = YuvPlanarView{luma: luma, chromaB: blue, chromaR: red, alpha: alpha,
                                             lumaStride: 24, chromaStride: 23, alphaStride: 25,
                                             width: size[0], height: size[1], chromaShift: layout == 0 ? 0 : 1,
                                             fullHeightChroma: layout != 2, matrix: matrix, studioRange: studio}
                    let chromaWidth  = cast(u64, view.chromaWidth())
                    let chromaHeight = cast(u64, view.chromaHeight())
                    view.luma    = luma[until cast(u64, view.height - 1) * view.lumaStride + cast(u64, view.width)]
                    view.chromaB = blue[until (chromaHeight - 1) * view.chromaStride + chromaWidth]
                    view.chromaR = red[until (chromaHeight - 1) * view.chromaStride + chromaWidth]
                    view.alpha   = alpha[until cast(u64, view.height - 1) * view.alphaStride + cast(u64, view.width)]
                    var expected: Image
                    view.convertToImage(ref expected)
                    var actual = Image.create(view.width, view.height, .RGBA8)
                    actual.metadata.add({signature: 7})
                    let address = actual.pixels.storage()
                    if let discrete = hardware
                    {
                        Swag.require((try view.convertToImage(ref actual, .Gpu, discrete)) == .Gpu)
                        Swag.require(actual.pixels.storage() == address and actual.metadata.count == 1)
                    }
                    else
                    {
                        actual = try view.planarImageGpu(true, device)
                    }
                    Swag.require(actual.pixelFormat == .RGBA8 and actual.alphaMode == .Straight)
                    Swag.require(Slice.equals(actual.pixels.toSlice(), expected.pixels.toSlice()))

                    view.convertToRgb(ref expected)
                    if let discrete = hardware
                    {
                        Swag.require((try view.convertToRgb(ref actual, .Gpu, discrete)) == .Gpu)
                    }
                    else
                    {
                        actual = try view.planarImageGpu(false, device)
                    }
                    Swag.require(actual.pixelFormat == .RGB8 and Slice.equals(actual.pixels.toSlice(), expected.pixels.toSlice()))
                    if view.height >= 5 and matrix == .Bt709
                    {
                        try verifyYuvGpuRows(ref view, device, hardware)
                    }
                }
            }
        }
    }
}

private func verifyYuvGpuRows(view: *const YuvPlanarView, device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice) fail
{
    let color = Color.fromRgb(1, 21, 79)
    for range in [[0, 1], [1, 2], [2, 4], [view.height - 1, view.height]]
    {
        let first = range[0]
        let end = range[1]
        var expected = Image.create(view.width, view.height, .RGB8)
        expected.fill(color)
        view.convertRowsToRgb(ref expected, first, end)
        if let adapter = hardware
        {
            var actual = Image.create(view.width, view.height, .RGB8)
            actual.fill(color)
            actual.setColorEncoding(.Srgb)
            actual.metadata.add({signature: 7})
            let address = actual.pixels.storage()
            Swag.require((try view.convertRowsToRgb(ref actual, first, end, .Gpu, adapter)) == .Gpu)
            Swag.require(actual.pixels.storage() == address and actual.metadata[0].signature == 7 and actual.colorEncoding == .Srgb)
            Swag.require(Slice.equals(actual.pixels.toSlice(), expected.pixels.toSlice()))
        }
        else
        {
            let actual = try view.planarRowsGpu(false, first, end, device)
            let start = cast(u64, view.height - end) * cast(u64, expected.rowStride)
            Swag.require(actual.width == view.width and actual.height == end - first and actual.pixelFormat == .RGB8)
            Swag.require(Slice.equals(actual.pixels.toSlice(), expected.pixels.toSlice()[start until start + actual.byteCount]))
        }
    }
}
