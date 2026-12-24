#global private

using Core, Core.Math

// The shaders of the renderer, run with their checks: `submit` fails with a
// [[Prism.ShaderFaultError]] when one of them does something undefined. Small images are enough, as
// what these tests state is that the shaders run cleanly, not what they draw: the goldens do that.

const CheckedSize = 48_u32

// Renders `fixture` for three frames under `settings` on a device that checks its shaders.
func renderChecked(fixture: string, settings: Prism.RenderSettings, rayQuery = false)
{
    let device = expect openCpuTestDevice(rayQuery: rayQuery)
    defer closeCpuTestDevice(device)
    discard expect renderGi(device, fixture, CheckedSize, settings, 3)
}

// Returns settings with every effect of the screen and of the probes.
func everyEffect()->Prism.RenderSettings
{
    var result = screenSpaceSettings()
    result.screenSpace.reflections.enabled  = true
    result.screenSpace.occlusion.enabled    = true
    result.screenSpace.antiAliasing.enabled = true
    result.contactShadows.enabled           = true
    result.globalIllumination.enabled       = true
    result.globalIllumination.raysPerProbe  = 16
    result.globalIllumination.rayBudget     = 4096
    result.volumetricFog.enabled            = true
    result.volumetricFog.slices             = 16
    result.autoExposure.enabled             = true
    result.bloom.intensity                  = 0.1
    result.shadows.enabled                  = true
    result.shadows.softShadows              = true
    return result
}

#test
{
    renderChecked("relay-gold.glb", everyEffect())
}

#test
{
    var settings = everyEffect()
    settings.tracedReflections.enabled     = true
    settings.shadows.traced                = {enabled: true, rays: 2}
    settings.screenSpace.occlusion.traced  = true
    renderChecked("relay-silver.glb", settings)
    renderChecked("relay-silver.glb", settings, rayQuery: true)
}

#test
{
    var settings = everyEffect()
    settings.solarSky.enabled     = true
    settings.environmentIntensity = 1
    renderChecked("dye-ocean.glb", settings)
    renderChecked("transparency-lighting.glb", settings)
}

#test
{
    var settings = cpuRenderSettings()
    settings.samples = 4
    renderChecked("pbr-material-gallery.glb", settings)
    renderChecked("transparency-mask.glb", settings)
}
