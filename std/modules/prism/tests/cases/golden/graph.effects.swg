#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// One golden per effect of the frame, each switched on alone, with the screen-space frame it needs,
// over the cheapest settings of a lit
// grid, so that the passes, resources and barriers an effect adds show as the difference from
// `graph/forward.studio.noshadows`.

func effectGolden(name: string, change: func||(*RenderSettings), run: GraphRun = {})
{
    var scene    = gridScene(3, 3)
    var settings = graphSettings()
    settings.shadows.enabled = false
    change(ref settings)
    discard expect graphGolden(name, ref scene, settings, run)
}

#[Swag.TestTag("golden")]
#test
{
    effectGolden("graph/effect.screenspace", func(settings: *RenderSettings) { settings.screenSpace.enabled = true })
}

#[Swag.TestTag("golden")]
#test
{
    effectGolden("graph/effect.gi", func(settings: *RenderSettings) { settings.globalIllumination.enabled = true })
}

#[Swag.TestTag("golden")]
#test
{
    effectGolden("graph/effect.contactshadows", func(settings: *RenderSettings)
    {
        settings.screenSpace.enabled    = true
        settings.contactShadows.enabled = true
    })
}

#[Swag.TestTag("golden")]
#test
{
    effectGolden("graph/effect.fog", func(settings: *RenderSettings)
    {
        // A fog without a medium costs nothing: give the height profile a density.
        settings.volumetricFog.enabled = true
        settings.volumetricFog.density = 0.025
    })
}

#[Swag.TestTag("golden")]
#test
{
    effectGolden("graph/effect.bloom", func(settings: *RenderSettings) { settings.bloom.intensity = 0.04 })
}

#[Swag.TestTag("golden")]
#test
{
    effectGolden("graph/effect.autoexposure", func(settings: *RenderSettings) { settings.autoExposure.enabled = true })
}

#[Swag.TestTag("golden")]
#test
{
    effectGolden("graph/effect.tracedreflections", func(settings: *RenderSettings)
    {
        settings.screenSpace.enabled       = true
        settings.tracedReflections.enabled = true
    })
}

#[Swag.TestTag("golden")]
#test
{
    effectGolden("graph/effect.lightclusters", func(settings: *RenderSettings) { settings.gpuLightClusters = true })
}

// A temporal upscale from half the target's size, which needs the screen-space passes.
#[Swag.TestTag("golden")]
#test
{
    effectGolden("graph/effect.upscaling.temporal",
                 func(settings: *RenderSettings)
                 {
                     settings.screenSpace.enabled  = true
                     settings.resolution.maxScale  = 0.5
                     settings.resolution.upscaling = .Temporal
                 },
                 {frames: 3})
}

// A spatial upscale needs no history.
#[Swag.TestTag("golden")]
#test
{
    effectGolden("graph/effect.upscaling.spatial", func(settings: *RenderSettings)
    {
        settings.resolution.maxScale  = 0.5
        settings.resolution.upscaling = .Spatial
        settings.resolution.sharpness = 0.5
    })
}

// Temporal anti-aliasing of the screen-space frame.
#[Swag.TestTag("golden")]
#test
{
    effectGolden("graph/effect.taa",
                 func(settings: *RenderSettings)
                 {
                     settings.screenSpace.enabled = true
                     settings.screenSpace.antiAliasing.enabled = true
                 },
                 {frames: 3})
}
