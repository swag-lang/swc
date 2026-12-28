#global private

using Core

internal func verifyPackedAdjustments(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
{
    for format in [PixelFormat.RGB8, .BGR8, .Gray8, .GrayAlpha8, .Gray16, .GrayAlpha16, .RGB16, .RGBA16]
    {
        let bits = format.bitDepth()
        let channels = cast(u32, format.channels())
        var input = Image.create(bits == 8 ? 17 : 257, bits == 8 ? 17 : 257, format)
        input.setColorEncoding(.Srgb)
        input.metadata.add({tag: "curve", signature: 89})
        let bytes = input.pixels.toSlice()
        for pixel in cast(u32, input.width * input.height)
        {
            for channel in channels
            {
                let index = pixel * channels + channel
                let value = pixel * 17 + channel * 17791
                if bits == 8
                {
                    bytes[index] = cast #wrap(u8, value)
                }
                else
                {
                    Slice.storeAt(bytes, index * 2, cast #wrap(u16, value))
                }
            }
        }

        for adjustment in [PackedAdjustment.Gamma, .Contrast, .Lightness]
        {
            for factor in [0.57_f32, -0.31, 1.4]
            {
                var native = input
                var gpu = input
                switch adjustment
                {
                case .Gamma:     native.gamma(factor)
                case .Contrast:  native.contrast(factor)
                case .Lightness: native.lightness(factor)
                }

                if let adapter = hardware
                {
                    var placement: Swag.ComputePlacement
                    switch adjustment
                    {
                    case .Gamma:     placement = try gpu.gamma(factor, .Gpu, adapter)
                    case .Contrast:  placement = try gpu.contrast(factor, .Gpu, adapter)
                    case .Lightness: placement = try gpu.lightness(factor, .Gpu, adapter)
                    }
                    Swag.require(placement == .Gpu)
                }
                else
                {
                    try gpu.adjustPackedGpu(adjustment, factor, device)
                }
                Swag.require(Slice.equals(gpu.pixels.toSlice(), native.pixels.toSlice()))
                Swag.require(gpu.metadata[0].signature == 89 and gpu.colorEncoding == .Srgb and gpu.alphaMode == .Straight)
            }
        }
    }
}

internal func verifyPackedFade(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
{
    let tint = Color.fromArgb(19_u8, 217_u8, 17_u8, 83_u8)
    for format in [PixelFormat.RGB8, .BGR8, .Gray8, .GrayAlpha8, .RGB16, .RGBA16, .Gray16, .GrayAlpha16]
    {
        let dimension = format.bitDepth() == 16 ? 257 : 17
        let channels = cast(u32, format.channels())
        var input = Image.create(dimension, dimension, format)
        input.setColorEncoding(.Srgb)
        input.metadata.add({tag: "fade", signature: 70})
        let bytes = input.pixels.toSlice()
        for i in cast(u32, input.width * input.height)
        {
            for channel in channels
            {
                let at = i * channels + channel
                let value = i * 31 + channel * 11353
                if format.bitDepth() == 16
                {
                    Slice.storeAt(bytes, at * 2, cast #wrap(u16, value))
                }
                else
                {
                    bytes[at] = cast #wrap(u8, value)
                }
            }
        }

        for blend in [0_f32, 0.321, 0.5, 1]
        {
            var native = input
            native.fade(tint, blend)
            var actual = input
            if let adapter = hardware
            {
                Swag.require(try actual.fade(tint, blend, .Gpu, adapter) == .Gpu)
            }
            else
            {
                try actual.fadeGpu(tint, blend, device)
            }

            Swag.require(Slice.equals(actual.pixels.toSlice(), native.pixels.toSlice()))
            Swag.require(actual.metadata[0].signature == 70 and actual.colorEncoding == .Srgb and actual.alphaMode == .Straight)
        }
    }
}
