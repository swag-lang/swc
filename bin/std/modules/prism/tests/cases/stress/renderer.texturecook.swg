#global private

using Core

// Separate fixed per-image costs from filtering large levels. Leave compression out
// so encoder time cannot mask a change in the sRGB mip chain.
#[Swag.TestTag("stress")]
#test
{
    func measure(size: s32, count: u64)
    {
        var image = Pixel.Image.create(size, size, .RGBA8)
        for ref byte, index in image.pixels
        {
            deref byte = cast(u8, (index * 37 + (index >> 8)) & 255)
        }

        let cook = TextureCook.create(true, .Rgba8, linearLight: true)
        var watch: Time.Stopwatch
        watch.start()
        for count
        {
            let cooked = expect cook.cook(image)
            Swag.require(cooked.levels.back().count == 4)
        }

        watch.stop()
        let cooked = expect cook.cook(image)
        var hash = 0_u64
        for level in cooked.levels
        {
            hash = Hash.xxHash64(level.toSlice(), hash)
        }

        Console.printf("% sRGB textures of % x % in % us, hash %\n", count, size, size, watch.elapsedMicroseconds(), hash)
    }

    measure(32, 1000)
    measure(4096, 3)
}
