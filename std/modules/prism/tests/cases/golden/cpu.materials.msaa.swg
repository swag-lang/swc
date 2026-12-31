#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Four samples per pixel on an edge-rich scene, the gallery's spheres seen obliquely: the edges
// hold intermediate values that one sample does not, and the frame is the same on every run.
#[Swag.TestTag("golden")]
#test
{
    let device = expect openCpuGoldenDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device
    var renderer     = expect createGoldenRenderer(gpu)
    let target       = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)

    var settings = cpuRenderSettings()
    settings.samples = 4
    var msaa = expect renderFixture(gpu, ref renderer, target, "pbr-material-gallery.glb", settings, yawDegrees: 40, pitchDegrees: 30)
    settings.samples = 1
    var single = expect renderFixture(gpu, ref renderer, target, "pbr-material-gallery.glb", settings, yawDegrees: 40, pitchDegrees: 30)
    Swag.require(not sameBytes(msaa, single))
    assertGolden(ref msaa, "cpu/materials/msaa4")
}
