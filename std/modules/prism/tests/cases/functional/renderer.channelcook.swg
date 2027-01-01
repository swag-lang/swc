#global #[Swag.StrictSafety]
#global private

using Core

// Simulate a device that failed to open. The entire chain must retain the CPU recipe.
#test
{
    var unavailable: TextureCookDevice
    unavailable.opened = true
    var image = Pixel.Image.create(17, 11, .RGBA8)
    for i in image.pixels.count
    {
        image.pixels[i] = cast(u8, (i * 43 + i / 5) & 255)
    }

    for normal in [true, false]
    {
        var cook = TextureCook.create(true, normal ? .Bc7 : .Bc4, linearLight: false)
        if normal
        {
            cook.candidate = .Bc5
        }

        let reference = expect cook.cook(image)
        let actual    = expect cook.cook(image, ref unavailable)
        Swag.require(not actual.vulkanChannels and not actual.vulkanBc7)
        Swag.require(actual.format == reference.format and actual.levels.count == reference.levels.count)
        Swag.require(actual.levels.count == TextureCook.levelCountOf(17, 11))
        for bytes, index in reference.levels
        {
            Swag.require(Slice.equals(bytes.toSlice(), actual.levels[index].toSlice()))
        }
    }
}
