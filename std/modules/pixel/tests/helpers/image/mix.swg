#global internal

using Core

const ByteMixPositions: [10] struct { x, y: s32 } =
    [{0, 0}, {8, 1}, {-3, 5}, {-3, -2}, {11, -2}, {15, 7}, {-7, -4}, {81, 11},
     {Swag.S32.Min, 5}, {6, Swag.S32.Max}]

func byteMixTestImage(format: PixelFormat, width, height: s32, initial: u32)->Image
{
    var image = Image.create(width, height, format)
    image.setColorEncoding(.Srgb)
    image.metadata.add({tag: "composition", signature: initial})
    let bytes = image.pixels.toSlice()
    var seed = initial
    for i in image.byteCount / 4
    {
        Slice.storeAt(bytes, 4 * i, nextRandom(ref seed))
    }
    return image
}

func assertByteMixImage(actual, reference, base, overlay: *const Image, x, y: s32, mode: Image.MixMode)
{
    Swag.require(actual.width == base.width and actual.height == base.height)
    Swag.require(actual.pixelFormat == base.pixelFormat and actual.alphaMode == base.alphaMode)
    Swag.require(actual.colorEncoding == base.colorEncoding)
    for i in base.byteCount / 4
    {
        let localX = cast(s64, i % cast(u64, base.width)) - cast(s64, x)
        let localY = cast(s64, i / cast(u64, base.width)) - cast(s64, y)
        let at = i * 4
        if localX < 0 or localY < 0 or localX >= cast(s64, overlay.width) or localY >= cast(s64, overlay.height)
        {
            Swag.require(Slice.loadAt!{u32}(actual.pixels.toSlice(), at) == Slice.loadAt!{u32}(base.pixels.toSlice(), at))
        }
        else if mode == .Copy
        {
            Swag.require(Slice.loadAt!{u32}(actual.pixels.toSlice(), at) == Slice.loadAt!{u32}(reference.pixels.toSlice(), at))
        }
        else
        {
            Swag.require(actual.pixels[at + 3] == reference.pixels[at + 3])
            for lane in 3_u64
            {
                let delta = cast(s32, actual.pixels[at + lane]) - cast(s32, reference.pixels[at + lane])
                Swag.require(Math.abs(delta) <= 1)
            }
        }
    }
}

func verifyPackedMixCopy(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
{
    for format in PackedRearrangeTestFormats
    {
        for alpha in [AlphaMode.Straight, .Premultiplied] where format.hasAlpha() or alpha == .Straight
        {
            let base = expandTestImage(format, alpha, 17, 7)
            var overlay = expandTestImage(format, alpha, 9, 5)
            if format.isFloat()
            {
                overlay.setColorEncoding(.Linear)
            }
            for ref byte, index in overlay.pixels.toSlice()
            {
                deref byte = cast #wrap(u8, 151 * index + 47)
            }
            let original = overlay
            for position in ByteMixPositions
            {
                let native = base.mixed(overlay, position.x, position.y, .Copy)
                var actual: Image
                if let adapter = hardware
                {
                    let result = try base.mixed(overlay, position.x, position.y, .Copy, .Gpu, adapter)
                    Swag.require(result.placement == .Gpu and result.image.metadata[0].signature == 23)
                    actual = result.image
                }
                else
                {
                    actual = try base.mixedByteGpu(ref overlay, position.x, position.y, .Copy, device)
                }
                Swag.require(actual.pixelFormat == format and actual.alphaMode == alpha and actual.colorEncoding == base.colorEncoding)
                Swag.require(Slice.equals(actual.pixels.toSlice(), native.pixels.toSlice()))
            }
            Swag.require(Slice.equals(overlay.pixels.toSlice(), original.pixels.toSlice()))
        }
    }

    var aliased = expandTestImage(.RGBF16, .Straight, 13, 9)
    let native = aliased.mixed(aliased, 2, -1, .Copy)
    if let adapter = hardware
    {
        Swag.require(try aliased.mix(aliased, 2, -1, .Copy, .Gpu, adapter) == .Gpu)
        assertRearrangedImage(ref aliased, ref native)
    }
    else
    {
        let actual = try aliased.mixedByteGpu(ref aliased, 2, -1, .Copy, device)
        Swag.require(Slice.equals(actual.pixels.toSlice(), native.pixels.toSlice()))
    }
}
