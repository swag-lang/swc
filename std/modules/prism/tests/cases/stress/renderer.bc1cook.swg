#global #[Swag.StrictSafety]
#global private

using Core

// Opaque stepped ramps have flat blocks at the top and mixed blocks in the mip tail.
#[Swag.TestTag("stress")]
#test
{
    var image = Pixel.Image.create(2048, 2048, .RGBA8)
    for pixel in 2048 * 2048
    {
        let gray = cast(u8, (pixel % 2048) >> 3)
        for channel in 3
        {
            image.pixels[pixel * 4 + channel] = gray
        }

        image.pixels[pixel * 4 + 3] = 255
    }

    var cook = TextureCook.create(true, .Bc7, linearLight: false)
    cook.candidate = .Bc1
    var watch: Time.Stopwatch
    watch.start()
    let cooked = expect cook.cook(image)
    watch.stop()
    Swag.require(cooked.format == .Bc1 and cooked.levels.count == 12)
    var hash = 0_u64
    for level in cooked.levels
    {
        hash = Hash.xxHash64(level.toSlice(), hash)
    }

    Swag.require(hash == 5269942665984986832)
    Console.printf("BC1 in % us, hash %\n", watch.elapsedMicroseconds(), hash)
}
