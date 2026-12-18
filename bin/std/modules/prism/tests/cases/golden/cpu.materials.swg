#global private

using Core, Core.Math

// The PBR material gallery on the CPU device: two views, every tone mapper at one exposure, and
// two other exposures. Each image must differ from every other one.
#[Swag.TestTag("golden")]
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device
    var renderer     = expect createGoldenRenderer(gpu)
    let target       = expect gpu.createTarget({width: 96, height: 96})
    defer gpu.destroyTarget(target)

    var images: Array!{Pixel.Image}
    var names:  Array!{String}
    let fixture = "pbr-material-gallery.glb"

    var settings = cpuRenderSettings()
    images.add(expect renderFixture(gpu, ref renderer, target, fixture, settings))
    names.add(String.from("gallery"))
    images.add(expect renderFixture(gpu, ref renderer, target, fixture, settings, yawDegrees: 40, pitchDegrees: 30))
    names.add(String.from("gallery-oblique"))

    settings.exposure = {0.25}
    images.add(expect renderFixture(gpu, ref renderer, target, fixture, settings))
    names.add(String.from("exposure-quarter"))

    settings.exposure = {2}
    let mappers     = [ToneMapper.Clamp, .PbrNeutral, .Aces, .Agx, .AgxPunchy]
    let mapperNames = ["clamp", "pbrneutral", "aces", "agx", "agxpunchy"]
    for i in mappers.count
    {
        settings.toneMapper = mappers[i]
        images.add(expect renderFixture(gpu, ref renderer, target, fixture, settings))
        names.add(Format.toString("tonemap-%", mapperNames[i]))
    }

    for i in images.count
    {
        for j in i
        {
            Swag.require(not sameBytes(images[i], images[j]), Format.toString("% equals %", names[i], names[j]))
        }

        let name = Format.toString("cpu/materials/%", names[i])
        let agx  = names[i] == "tonemap-agx" or names[i] == "tonemap-agxpunchy"
        assertGolden(ref images[i], agx ? windowsGoldenName(name) : name)
    }
}
