#global #[Swag.StrictSafety]
#global private

using Core, Gpu.Vulkan

// Time the CPU BC7 mip chains of the gallery's embedded material textures.
// Loading and hashing stay outside the timed interval. The hashes of this file
// hold in every build configuration.
#[Swag.TestTag("stress")]
#test
{
    let scene = expect Scene.load(testFixturePath("pbr-material-gallery.glb"))
    let cook  = TextureCook.create(true, .Bc7, linearLight: false)
    Swag.require(scene.images.count == 24)

    var watch: Time.Stopwatch
    var hash = 0_u64
    for image in scene.images
    {
        watch.start()
        let cooked = expect cook.cook(image)
        watch.stop()
        Swag.require(cooked.format == .Bc7 and not cooked.vulkanBc7)
        Swag.require(cooked.levels.count == TextureCook.levelCountOf(cooked.width, cooked.height))
        for level, index in cooked.levels
        {
            let width  = Math.max(cooked.width >> index, 1)
            let height = Math.max(cooked.height >> index, 1)
            Swag.require(level.count == ((width + 3) / 4) * ((height + 3) / 4) * 16)
            hash = Hash.xxHash64(level.toSlice(), hash)
        }
    }

    Swag.require(hash == 17753105350495702751_u64)
    Console.printf("% BC7 textures in % us, hash %\n", scene.images.count, watch.elapsedMicroseconds(), hash)
}

// A horizontal band repeats across worker boundaries. Each block contains
// four different rows, and its alpha changes independently of its color.
#[Swag.TestTag("stress")]
#test
{
    var image = Pixel.Image.create(1024, 1024, .RGBA8)
    for y in 1024
    {
        for x in 1024
        {
            let at = (y * 1024 + x) * 4
            image.pixels[at]     = cast(u8, y / 4)
            image.pixels[at + 1] = cast(u8, 255 - y / 4)
            image.pixels[at + 2] = cast(u8, y % 256)
            image.pixels[at + 3] = cast(u8, (y * 3) % 256)
        }
    }

    let cook = TextureCook.create(true, .Bc7, linearLight: false)
    var watch: Time.Stopwatch
    watch.start()
    let cooked = expect cook.cook(image)
    watch.stop()
    var hash = 0_u64
    for level in cooked.levels
    {
        hash = Hash.xxHash64(level.toSlice(), hash)
    }

    Swag.require(hash == 17614948671058219861_u64)
    Console.printf("BC7 ramp in % us, hash %\n", watch.elapsedMicroseconds(), hash)
}

// High-contrast texels force partition and separate-alpha fits. Alternate
// opaque and translucent blocks to cover both searches in the same mip chain.
#[Swag.TestTag("stress")]
#test
{
    var image = Pixel.Image.create(512, 512, .RGBA8)
    var state = 17_u64
    for ref byte, index in image.pixels
    {
        state      = (state * 1664525 + 1013904223) & 0xFFFF_FFFF
        deref byte = index % 4 == 3 and (index / 16) % 2 == 0 ? 255 : cast(u8, state >> 24)
    }

    let cook = TextureCook.create(true, .Bc7, linearLight: false)
    var watch: Time.Stopwatch
    watch.start()
    let cooked = expect cook.cook(image)
    watch.stop()
    var hash = 0_u64
    for level in cooked.levels
    {
        hash = Hash.xxHash64(level.toSlice(), hash)
    }

    Swag.require(cooked.format == .Bc7 and cooked.levels.count == 10 and not cooked.vulkanBc7)
    Swag.require(hash == 6860012585361413954_u64)
    Console.printf("BC7 noise in % us, hash %\n", watch.elapsedMicroseconds(), hash)
}

// Smooth gradients exercise mode 6 with distinct neighbouring blocks.
#[Swag.TestTag("stress")]
#test
{
    var image = Pixel.Image.create(1024, 1024, .RGBA8)
    for y in 1024
    {
        for x in 1024
        {
            let at = (y * 1024 + x) * 4
            image.pixels[at]     = cast(u8, x % 256)
            image.pixels[at + 1] = cast(u8, y % 256)
            image.pixels[at + 2] = cast(u8, ((x + y) / 2) % 256)
            image.pixels[at + 3] = 255
        }
    }

    let cook = TextureCook.create(true, .Bc7, linearLight: false)
    var watch: Time.Stopwatch
    watch.start()
    let cooked = expect cook.cook(image)
    watch.stop()
    var hash = 0_u64
    for level in cooked.levels
    {
        hash = Hash.xxHash64(level.toSlice(), hash)
    }

    Swag.require(cooked.format == .Bc7 and cooked.levels.count == 11 and not cooked.vulkanBc7)
    Swag.require(hash == 9023408317051338840_u64)
    Console.printf("BC7 smooth in % us, hash %\n", watch.elapsedMicroseconds(), hash)
}
