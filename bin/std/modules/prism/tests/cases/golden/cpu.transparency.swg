#global private

using Core, Core.Math

// The transparency and absorption fixtures on the CPU device. Each golden is also compared with
// the same scene after the feature it shows is switched off.
#[Swag.TestTag("golden")]
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device
    var renderer     = expect createGoldenRenderer(gpu)
    let target       = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)
    let settings = cpuRenderSettings()

    // Blended surfaces: depth ordering, intersecting planes, layering, overdraw and lit blend.
    for name in ["transparency-depth", "transparency-intersection", "transparency-layering", "transparency-lighting", "transparency-overdraw"]
    {
        var image  = expect renderFixture(gpu, ref renderer, target, Format.toString("%.glb", name), settings)
        var opaque = expect renderFixture(gpu, ref renderer, target, Format.toString("%.glb", name), settings, edit: .Opaque)
        Swag.require(not sameBytes(image, opaque), name)
        assertGolden(ref image, Format.toString("cpu/transparency/%", name))
    }

    // Alpha mask, seen from the front and obliquely.
    var mask    = expect renderFixture(gpu, ref renderer, target, "transparency-mask.glb", settings)
    var opaque  = expect renderFixture(gpu, ref renderer, target, "transparency-mask.glb", settings, edit: .Opaque)
    var oblique = expect renderFixture(gpu, ref renderer, target, "transparency-mask.glb", settings, yawDegrees: 35, pitchDegrees: 20)
    Swag.require(not sameBytes(mask, opaque))
    Swag.require(not sameBytes(mask, oblique))
    assertGolden(ref mask, "cpu/transparency/transparency-mask")
    assertGolden(ref oblique, "cpu/transparency/transparency-mask-oblique")

    // Absorption of the volumes.
    for name in ["dye-dense", "dye-honey", "dye-ocean"]
    {
        var image = expect renderFixture(gpu, ref renderer, target, Format.toString("%.glb", name), settings)
        var clear = expect renderFixture(gpu, ref renderer, target, Format.toString("%.glb", name), settings, edit: .NoAbsorption)
        Swag.require(not sameBytes(image, clear), name)
        let golden = Format.toString("cpu/transparency/%", name)
        assertGolden(ref image, name == "dye-dense" ? windowsGoldenName(golden) : golden)
    }
}
