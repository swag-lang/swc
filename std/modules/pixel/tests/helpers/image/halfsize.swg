#global internal

using Core

func byteHalfTestImage(format: PixelFormat, mode: AlphaMode, width, height: s32)->Image
{
    var image = Image.create(width, height, format, alphaMode: mode)
    image.setColorEncoding(.Srgb)
    image.metadata.add({tag: "half-size", signature: 37})
    let bytes = image.pixels.toSlice()
    var seed = 0x7ACE2371_u32
    for i in image.byteCount / 4
    {
        Slice.storeAt(bytes, 4 * i, nextRandom(ref seed))
    }
    return image
}

func assertByteHalfImage(actual, reference, input: *const Image)
{
    Swag.require(actual.width == input.width / 2 and actual.height == input.height / 2)
    Swag.require(actual.pixelFormat == input.pixelFormat and actual.alphaMode == input.alphaMode)
    Swag.require(actual.colorEncoding == input.colorEncoding)
    let tolerance = input.alphaMode == .Straight ? 1_s32 : 0_s32
    let rowStride = cast(u64, input.rowStride)
    for i in actual.byteCount / 4
    {
        let destinationWidth = cast(u64, actual.width)
        let first = 2 * (i / destinationWidth) * rowStride + (i % destinationWidth) * 8
        let next  = first + rowStride
        let alphaSum = cast(u32, input.pixels[first + 3]) + input.pixels[first + 7] +
                       input.pixels[next + 3] + input.pixels[next + 7]
        let at = i * 4
        for lane in 4_u64
        {
            let native = reference.pixels[at + lane]
            let gpu    = actual.pixels[at + lane]
            let delta  = Math.abs(cast(s32, gpu) - cast(s32, native))
            Swag.require(delta <= tolerance)
            if lane == 3 and alphaSum % 4 != 2
            {
                Swag.require(delta == 0)
            }
        }
    }
}

func verifyPackedHalf(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
{
    for format in [PixelFormat.RGB8, .BGR8, .Gray8, .GrayAlpha8, .Gray16, .GrayAlpha16, .RGB16, .RGBA16]
    {
        let bytes = format.bitDepth() / 8
        let exact = format == .RGB8 or format == .BGR8
        let limit = exact ? 0 : 1
        for size in [[2, 2], [3, 5], [17, 7], [113, 31]]
        {
            for mode in [AlphaMode.Straight, .Premultiplied]
            {
                if mode == .Premultiplied and not format.hasAlpha()
                {
                    continue
                }

                var input = byteHalfTestImage(format, mode, size[0], size[1])
                let data = input.pixels.toSlice()
                var seed = 0x0547_E2D1_u32
                for offset in input.byteCount
                {
                    data[offset] = cast #wrap(u8, nextRandom(ref seed))
                }
                if format.hasAlpha() and size[0] == 2
                {
                    for i in 4_u64
                    {
                        let alpha = (i + 1) * input.bytesPerPixel - bytes
                        data[alpha] = 0
                        if bytes == 2
                        {
                            data[alpha + 1] = 0
                        }
                    }
                }

                let native = input.halved()
                var actual: Image
                if let adapter = hardware
                {
                    let copy = try input.halved(.Gpu, adapter)
                    Swag.require(copy.placement == .Gpu and copy.image.metadata[0].signature == 37)
                    actual = copy.image
                    let placement = try input.halve(.Gpu, adapter)
                    Swag.require(placement == .Gpu and input.metadata[0].signature == 37)
                    Swag.require(Slice.equals(input.pixels.toSlice(), actual.pixels.toSlice()))
                }
                else
                {
                    actual = try input.halvedIntegerGpu(device)
                }

                Swag.require(actual.width == native.width and actual.height == native.height)
                Swag.require(actual.pixelFormat == format and actual.alphaMode == mode)
                Swag.require(actual.colorEncoding == native.colorEncoding)
                for at in actual.byteCount / bytes
                {
                    let offset = at * bytes
                    let expected = bytes == 1 ? cast(s32, native.pixels[offset]) :
                                                cast(s32, Slice.loadAt!{u16}(native.pixels.toSlice(), offset))
                    let value = bytes == 1 ? cast(s32, actual.pixels[offset]) :
                                             cast(s32, Slice.loadAt!{u16}(actual.pixels.toSlice(), offset))
                    Swag.require(Math.abs(expected - value) <= limit)
                }
            }
        }
    }
}
