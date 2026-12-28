using Core

const WeightedGrayModes = [Image.ResizeMode.Bilinear, .Bicubic, .Gaussian, .Quadratic, .Hermite, .Hamming, .CatmullRom, .Area]

func weightedGrayInput(width: s32 = 17, height: s32 = 9)->Image
{
    var image = Image.create(width, height, .GrayF32)
    image.setColorEncoding(.Linear)
    var record = ImageMetadata{tag: "weighted gray", signature: 23}
    record.value.add([7_u8, 24, 39])
    image.metadata.add(#move record)

    const EdgeSamples = [0x3E7000A2_u32, 0x80000000, 0, 0x00000001, 0x80000001, 0x007FFFFF, 0x807FFFFF,
                         0x00800000, 0x80800000, 0x3F800000, 0xBF800000]
    let pixels = image.pixels.toSlice()
    for i in image.byteCount / 4
    {
        if i < EdgeSamples.count
        {
            Slice.storeAt(pixels, 4 * i, EdgeSamples[i])
        }
        else
        {
            let code = (i * 3317) % 65519
            Slice.storeAt(pixels, 4 * i, (cast(f32, code) - 32759.0) / 32759.0)
        }
    }

    return image
}

func verifyWeightedGrayResize(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
    where waits
{
    for thin in [[17, 9], [1, 9], [17, 1], [1, 1]]
    {
        let input = weightedGrayInput(thin[0], thin[1])
        for mode in WeightedGrayModes
        {
            for size in [[1, 1], [0, 13], [19, 0], [7, 11], thin]
            {
                let native = input.resized(size[0], size[1], mode)
                if let adapter = hardware
                {
                    let actual = try input.resized(size[0], size[1], mode, .Gpu, adapter)
                    Swag.require(actual.placement == .Gpu)
                    assertRearrangedImage(ref actual.image, ref native)
                }
                else
                {
                    let actual = try input.weightedResizeGpu(native.width, native.height, mode, device)
                    assertWeightedResize(ref actual, ref native)
                }
            }
        }
    }

    let input = weightedGrayInput()
    Swag.require(input.bytesPerPixel == 4 and not input.pixelFormat.hasAlpha() and input.alphaMode == .Straight)
    for mode in WeightedGrayModes
    {
        for size in [[1, 7], [19, 1], [13, 14], [18, 8], [17, 9]]
        {
            let reference = input.covered(size[0], size[1], mode)
            if let adapter = hardware
            {
                let actual = try input.covered(size[0], size[1], mode, .Gpu, adapter)
                Swag.require(actual.placement == .Gpu)
                assertRearrangedImage(ref actual.image, ref reference)
            }
            else
            {
                let extent = fitImageExtent(input.aspectRatio(), size[0], size[1], true)
                let width  = extent.scaleWidth ? cast(s32, extent.scaled) : size[0]
                let height = extent.scaleWidth ? size[1] : cast(s32, extent.scaled)
                let region = WeightedResizeRegion{left: (width - size[0]) / 2,
                                                   bottom: height - size[1] - (height - size[1]) / 2,
                                                   width: size[0], height: size[1]}
                let actual = try input.weightedResizeGpu(width, height, mode, device, region)
                assertWeightedResize(ref actual, ref reference)
            }
        }
    }
}

func verifyWeightedGrayStorageLimit(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
    where waits
{
    let source = weightedGrayInput()
    var image = source
    let storage = image.pixels.storage()
    // The source, result, and contribution tables fit within 2 KiB. The intermediate needs 2628 bytes.
    if let adapter = hardware
    {
        requireError(try image.resize(73, 2, .Bilinear, .Gpu, adapter), Errors.BadParameterError)
        var output = weightedGrayInput(73, 2)
        let previous = output
        let targetStorage = output.pixels.storage()
        requireError(try image.resizedInto(ref output, 73, 2, .Bilinear, .Gpu, adapter), Errors.BadParameterError)
        assertRearrangedImage(ref output, ref previous)
        Swag.require(output.pixels.storage() == targetStorage)
    }
    else
    {
        requireError(try image.weightedResizeGpu(73, 2, .Bilinear, device), Errors.BadParameterError)
    }

    assertRearrangedImage(ref image, ref source)
    Swag.require(image.pixels.storage() == storage)
}
