#global private

using Core, Core.Math

// The screen-space lighting of the CPU device, alone and through its debug views, which the
// display shows as they are: the images match exact references per host. Each differs from
// the frame the technique does not touch.
#[Swag.TestTag("golden")]
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device
    let size         = 96_u32
    let frames       = 4_u32

    // Reflections: the mirrors of the forge show the room instead of the sky alone.
    var settings  = screenSpaceSettings()
    var reflected = expect renderGi(gpu, "forge-mirror.glb", size, settings, frames)
    settings.screenSpace.reflections.enabled = false
    let flat = expect renderGi(gpu, "forge-mirror.glb", size, settings, frames)
    Swag.check(hashOf(ref reflected) != hashOf(ref flat), "the reflections change nothing")
    Pixel.Testing.assertImageGolden(ref reflected, windowsGoldenName("cpu/screenspace/forge-reflections"))

    // A second renderer draws the same bytes.
    let again = expect renderGi(gpu, "forge-mirror.glb", size, screenSpaceSettings(), frames)
    Swag.check(hashOf(ref reflected) == hashOf(ref again), "the frames are not deterministic")

    // Ambient occlusion: the crevices of the cove are darker than the open walls.
    var occluded = expect renderGi(gpu, "salon-cove.glb", size, screenSpaceSettings(.AmbientOcclusion), frames)
    Swag.check(lowestLevel(ref occluded) < 200, "nothing is occluded")
    Pixel.Testing.assertImageGolden(ref occluded, "cpu/screenspace/cove-occlusion")

    // Reflection hits: the share of each lobe of the forge mirrors that the screen covers.
    var hits = expect renderGi(gpu, "forge-mirror.glb", size, screenSpaceSettings(.ReflectionHits), frames)
    Swag.check(meanLevel(ref hits) > 1, "the reflections hit nothing")
    Pixel.Testing.assertImageGolden(ref hits, windowsGoldenName("cpu/screenspace/forge-hits"))

    // Indirect diffuse light: the red wall of the well lights what stands in front of it.
    var diffuse = expect renderGi(gpu, "light-well-oculus.glb", size, screenSpaceSettings(.IndirectDiffuse), frames)
    Swag.check(meanLevel(ref diffuse) > 1, "the screen lights nothing")
    Pixel.Testing.assertImageGolden(ref diffuse, windowsGoldenName("cpu/screenspace/well-diffuse"))

    // Contact shadows: the sun's short shadows, at one frame as at the next.
    var sun = screenSpaceSettings()
    sun.contactShadows.enabled     = true
    sun.contactShadows.maxDistance = 1
    sun.contactShadows.strength    = 1
    var shaded = expect renderGi(gpu, "dye-ocean.glb", size, sun, 2)
    sun.contactShadows.enabled = false
    let lit = expect renderGi(gpu, "dye-ocean.glb", size, sun, 2)
    Swag.check(hashOf(ref shaded) != hashOf(ref lit), "the contact shadows change nothing")
    Pixel.Testing.assertImageGolden(ref shaded, windowsGoldenName("cpu/screenspace/dye-contact"))
}
