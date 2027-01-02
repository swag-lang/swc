#global #[Swag.StrictSafety]
#global private

using Core, Core.Math, Gpu.Vulkan

// The cube at non-square, odd, one-pixel-wide, three-pixel-high and one-pixel targets: the aspect ratio follows the
// target, and the degenerate targets render without a fault. Each image is exact.
#[Swag.TestTag("golden")]
#test
{
    var rig = expect GoldenRig.open()
    defer rig.close()
    var scene = expect Prism.Scene.load(testFixturePath("cube.glb"))
    expect rig.renderer.upload(ref scene)
    settleUploadedImages(rig.renderer)
    var world: Prism.RenderWorld
    world.extract(ref scene)
    let camera = orbit(ref scene, 35, 20, 1.3)

    const sizes: [?] struct {name: string, width, height: u32} = [
        {"wide", 96, 48}, {"tall", 48, 96}, {"odd", 37, 53}, {"column", 1, 64}, {"row", 64, 3}, {"pixel", 1, 1}]
    var images: Array!{Pixel.Image}
    for size in sizes
    {
        var image = expect rig.twice(ref world, camera, size.width, size.height)
        Swag.require(image.width == size.width and image.height == size.height)
        goldenCheck(ref image, Format.toString("cpu/aspect/%", size.name))
        for other in images where other.width == image.width and other.height == image.height
        {
            requireDifferent(image, other, 1, "two sizes render the same image")
        }

        images.add(#move image)
    }

    // The wide frame shows more of the scene sideways than the tall one: the cube takes a smaller
    // share of its width.
    var wideCube, tallCube: u32
    for x in images[0].width
    {
        wideCube += images[0].pixelColor(x, images[0].height / 2).argb != 0xFF000000 ? 1 : 0
    }

    for x in images[1].width
    {
        tallCube += images[1].pixelColor(x, images[1].height / 2).argb != 0xFF000000 ? 1 : 0
    }

    Swag.require(wideCube != 0 and tallCube != 0 and wideCube < 2 * tallCube)
}
