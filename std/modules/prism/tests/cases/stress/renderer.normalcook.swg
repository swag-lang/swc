#global #[Swag.StrictSafety]
#global private

using Core, Gpu.Vulkan

// The gallery stores base color, metallic roughness, normal and occlusion
// for each material. Cook the six normal maps with both planes at every mip.
#[Swag.TestTag("stress")]
#test
{
    let scene = expect Scene.load(testFixturePath("pbr-material-gallery.glb"))
    Swag.require(scene.images.count == 24)
    var cook = TextureCook.create(true, .Bc7, linearLight: false)
    cook.candidate = .Bc5

    var watch: Time.Stopwatch
    var hash = 0_u64
    for material in 6
    {
        let image = ref scene.images[material * 4 + 2]
        watch.start()
        let cooked = expect cook.cook(deref image)
        watch.stop()
        Swag.require(cooked.format == .Bc5)
        Swag.require(cooked.levels.count == TextureCook.levelCountOf(cooked.width, cooked.height))
        for level, index in cooked.levels
        {
            let width  = Math.max(cooked.width >> index, 1)
            let height = Math.max(cooked.height >> index, 1)
            Swag.require(level.count == ((width + 3) / 4) * ((height + 3) / 4) * 24)
            hash = Hash.xxHash64(level.toSlice(), hash)
        }
    }

    Swag.require(hash == 8235600438108238386_u64)
    Console.printf("6 normal maps in % us, hash %\n", watch.elapsedMicroseconds(), hash)
}
