using Core

internal func premultipliedMixInput(format: PixelFormat, width, height: s32, initial: u32, malformed = true)->Image
{
    var image = Image.create(width, height, format, alphaMode: malformed ? .Premultiplied : .Straight)
    image.setColorEncoding(.Srgb)
    image.metadata.add({tag: "premultiplied composition", signature: initial})
    let bytes = image.pixels.toSlice()
    var seed = initial
    for i in image.byteCount / 4
    {
        Slice.storeAt(bytes, 4 * i, nextRandom(ref seed))
        if i % 7 == 0
        {
            bytes[4 * i + 3] = 0
        }
        else if i % 7 == 1
        {
            bytes[4 * i + 3] = 1
        }
        else if i % 7 == 2
        {
            bytes[4 * i + 3] = 255
        }
    }

    if malformed
    {
        return image
    }
    return image.convertedAlphaTo(.Premultiplied)
}

internal func verifyPremultipliedAlphaPairs(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
    where waits
{
    var base = premultipliedMixInput(.BGRA8, 256, 256, 0x7AC12D01)
    var overlay = premultipliedMixInput(.RGBA8, 256, 256, 0x190E47B)
    for i in 65536_u64
    {
        let at = i * 4
        // Every alpha pair sees fully saturated colors, small codes, and
        // varying colors independently of the two alpha values.
        base.pixels[at] = 255
        base.pixels[at + 1] = 1
        base.pixels[at + 3] = cast(u8, i >> 8)
        overlay.pixels[at] = 2
        overlay.pixels[at + 1] = 255
        overlay.pixels[at + 3] = cast #wrap(u8, i)
    }

    let native = base.mixed(overlay, 0, 0, .SourceOver)
    var image: Image
    if let adapter = hardware
    {
        let result = try base.mixed(overlay, 0, 0, .SourceOver, .Gpu, adapter)
        Swag.require(result.placement == .Gpu and result.image.metadata[0].signature == 0x7AC12D01)
        image = result.image
    }
    else
    {
        image = try base.mixedByteGpu(ref overlay, 0, 0, .SourceOver, device)
    }

    assertByteMixImage(ref image, ref native, ref base, ref overlay, 0, 0, .SourceOver)
    Swag.require(Slice.loadAt!{u32}(image.pixels.toSlice(), 0) == 0)
    // An active color may exceed its output alpha when the stored inputs do.
    // The limit is the byte maximum, applied after blending.
    let at = (256 + 1) * 4
    Swag.require(image.pixels[at + 1] == 255 and image.pixels[at + 3] == 2)
}

internal func verifyPremultipliedMix(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
    where waits
{
    for dstFormat in [PixelFormat.RGBA8, .BGRA8]
    {
        for srcFormat in [PixelFormat.RGBA8, .BGRA8]
        {
            for malformed in [false, true]
            {
                let base = premultipliedMixInput(dstFormat, 17, 9, 0x7AC12D01, malformed)
                let overlay = premultipliedMixInput(srcFormat, 7, 5, 0x190E47B, malformed)
                let baseBefore = base
                let overlayBefore = overlay
                for position in ByteMixPositions
                {
                    let native = base.mixed(overlay, position.x, position.y, .SourceOver)
                    if let adapter = hardware
                    {
                        let result = try base.mixed(overlay, position.x, position.y, .SourceOver, .Gpu, adapter)
                        Swag.require(result.placement == .Gpu and result.image.metadata[0].signature == 0x7AC12D01)
                        assertByteMixImage(ref result.image, ref native, ref base, ref overlay, position.x, position.y, .SourceOver)

                        var inPlace = base
                        let placement = try inPlace.mix(overlay, position.x, position.y, .SourceOver, .Gpu, adapter)
                        Swag.require(placement == .Gpu and inPlace.metadata[0].signature == 0x7AC12D01)
                        assertByteMixImage(ref inPlace, ref native, ref base, ref overlay, position.x, position.y, .SourceOver)
                    }
                    else
                    {
                        let actual = try base.mixedByteGpu(ref overlay, position.x, position.y, .SourceOver, device)
                        assertByteMixImage(ref actual, ref native, ref base, ref overlay, position.x, position.y, .SourceOver)
                    }
                }

                assertExpandedStorage(ref base, ref baseBefore)
                assertExpandedStorage(ref overlay, ref overlayBefore)
            }
        }
    }

    var aliased = premultipliedMixInput(.BGRA8, 19, 17, 0x7AC12D01)
    let before = aliased
    let native = before.mixed(before, -2, 1, .SourceOver)
    if let adapter = hardware
    {
        Swag.require(try aliased.mix(aliased, -2, 1, .SourceOver, .Gpu, adapter) == .Gpu)
        assertByteMixImage(ref aliased, ref native, ref before, ref before, -2, 1, .SourceOver)
    }
    else
    {
        let actual = try aliased.mixedByteGpu(ref aliased, -2, 1, .SourceOver, device)
        assertByteMixImage(ref actual, ref native, ref before, ref before, -2, 1, .SourceOver)
        assertExpandedStorage(ref aliased, ref before)
    }
}
