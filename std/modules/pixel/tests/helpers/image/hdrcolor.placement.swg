#global private

using Core

internal func hdrPackedFixture(format: PixelFormat)->Image
{
    let dimension = format.isGrayscale() and format.bitDepth() == 16 ? 257 : 29
    var image = Image.create(dimension, dimension, format)
    image.metadata.add({tag: "hdr-packet", signature: 93})
    let source = image.pixels.toSlice()
    let bits = format.bitDepth()
    for i in source.count / (bits / 8)
    {
        let value = i * 909 + i / cast(u64, dimension) * 11259
        if bits == 8
        {
            source[i] = cast #wrap(u8, value)
        }
        else
        {
            Slice.storeAt(source, 2 * i, cast #wrap(u16, value))
        }
    }
    return image
}

internal func verifyHdrPackedColor(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
{
    let strict = supportsWeightedResizeFloat(device)
    for code in [1_u32, 9, 12]
    {
        let primaries = try ColorPrimaries.fromCicp(code)
        for transfer in [HdrTransfer.Pq, .Hlg]
        {
            let converter = try HdrColor.create(transfer, primaries)
            for format in [PixelFormat.Gray8, .Gray16, .RGB8, .BGR8, .RGB16] where transfer == .Pq or format.isGrayscale()
            {
                let input = hdrPackedFixture(format)
                var native = input
                converter.convert(ref native)
                if not format.isGrayscale() and not strict
                {
                    var error: Swag.Error
                    discard catch converter.convertHdrPackedGpu(ref input, device) into error
                    Swag.require(error.value() is ImageProcessingError)
                    continue
                }

                var actual: Image
                if let adapter = hardware
                {
                    actual = input
                    let used = try converter.convert(ref actual, .Gpu, adapter)
                    Swag.require(used == .Gpu and actual.metadata[0].signature == 93)
                }
                else
                {
                    actual = try converter.convertHdrPackedGpu(ref input, device)
                }

                Swag.require(actual.pixelFormat == native.pixelFormat and actual.colorEncoding == .Linear)
                Swag.require(Slice.equals(actual.pixels.toSlice(), native.pixels.toSlice()))
            }
        }
    }
}
