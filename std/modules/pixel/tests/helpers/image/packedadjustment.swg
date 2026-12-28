#global private

using Core

const PackedAdjustmentTestCases: [11] struct {format: PixelFormat, alphaMode: AlphaMode} =
    [{.RGB8, .Straight}, {.BGR8, .Straight}, {.Gray8, .Straight}, {.GrayAlpha8, .Straight},
     {.Gray16, .Straight}, {.GrayAlpha16, .Straight}, {.RGB16, .Straight}, {.RGBA16, .Straight},
     {.RGBA8, .Premultiplied}, {.BGRA8, .Premultiplied}, {.GrayAlpha8, .Premultiplied}]

internal func verifyPackedAdjustments(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
{
    for entry in PackedAdjustmentTestCases
    {
        let format = entry.format
        let alphaMode = entry.alphaMode
        let bits = format.bitDepth()
        let channels = cast(u32, format.channels())
        let associated = alphaMode == .Premultiplied
        let span = bits == 16 or associated ? 257 : 17
        var input = Image.create(span, span, format, alphaMode: alphaMode)
        input.setColorEncoding(.Srgb)
        input.metadata.add({tag: "curve", signature: 89})
        let bytes = input.pixels.toSlice()
        for pixel in cast(u32, input.width * input.height)
        {
            for channel in channels
            {
                let index = pixel * channels + channel
                let value = associated and channel + 1 == channels ? pixel >> 8 : pixel * 17 + channel * 17791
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
            for factor in [0.57_f32, -0.31, 1.4] where not associated or factor != 1.4
            {
                var native = input
                var gpu = input
                let pixels = gpu.pixels.buffer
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
                Swag.require(gpu.metadata[0].signature == 89 and gpu.colorEncoding == .Srgb and gpu.alphaMode == alphaMode)
                Swag.require(gpu.pixels.buffer == pixels)
            }
        }
    }
}

internal func verifyPackedFade(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
{
    let tint = Color.fromArgb(19_u8, 217_u8, 17_u8, 83_u8)
    for entry in PackedAdjustmentTestCases
    {
        let format = entry.format
        let alphaMode = entry.alphaMode
        let associated = alphaMode == .Premultiplied
        let dimension = format.bitDepth() == 16 or associated ? 257 : 17
        let channels = cast(u32, format.channels())
        var input = Image.create(dimension, dimension, format, alphaMode: alphaMode)
        input.setColorEncoding(.Srgb)
        input.metadata.add({tag: "fade", signature: 70})
        let bytes = input.pixels.toSlice()
        for i in cast(u32, input.width * input.height)
        {
            for channel in channels
            {
                let at = i * channels + channel
                let value = associated and channel + 1 == channels ? i >> 8 : i * 31 + channel * 11353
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

        for blend in [0_f32, 0.321, 0.5, 1] where not associated or blend != 0.5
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
            Swag.require(actual.metadata[0].signature == 70 and actual.colorEncoding == .Srgb and actual.alphaMode == alphaMode)
        }
    }
}
