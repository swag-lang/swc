#global private

using Core

// Time the CPU BC7 mip chains of the gallery's embedded material textures.
// Loading and hashing stay outside the timed interval.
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

    Console.printf("% BC7 textures in % us, hash %\n", scene.images.count, watch.elapsedMicroseconds(), hash)
}
