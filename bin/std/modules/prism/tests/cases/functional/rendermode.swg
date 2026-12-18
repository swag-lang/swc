#global private

// The lit mode leaves the settings as they are, whatever the quality level.
#test
{
    for quality in [RenderQuality.Low, .Medium, .High, .UltraHigh]
    {
        var settings: RenderSettings
        settings.setQuality(quality)
        let shown = settings.inMode(.Lit)
        Swag.require(shown.neutralLighting == settings.neutralLighting)
        Swag.require(shown.shadows.enabled == settings.shadows.enabled)
        Swag.require(shown.screenSpace.debugView == settings.screenSpace.debugView)
        Swag.require(shown.resolution.maxPixels == settings.resolution.maxPixels)
    }
}

// The neutral mode turns on the neutral lighting and nothing else, and leaves the settings it
// was called on as they were.
#test
{
    var settings: RenderSettings
    settings.setQuality(.UltraHigh)
    let shown = settings.inMode(.Neutral)
    Swag.require(shown.neutralLighting and not settings.neutralLighting)
    Swag.require(shown.shadows.enabled == settings.shadows.enabled)
    Swag.require(shown.resolution.maxPixels == settings.resolution.maxPixels)
}

// The ambient occlusion mode keeps the occlusion alone: no other term of the lighting stays on,
// but the render size and the upscaling of the quality level hold.
#test
{
    for quality in [RenderQuality.Low, .Medium, .High, .UltraHigh]
    {
        var settings: RenderSettings
        settings.setQuality(quality)
        let shown = settings.inMode(.AmbientOcclusion)
        Swag.require(shown.screenSpace.enabled and shown.screenSpace.occlusion.enabled)
        Swag.require(shown.screenSpace.debugView == .AmbientOcclusion)
        Swag.require(not shown.neutralLighting)
        Swag.require(not shown.shadows.enabled and not shown.globalIllumination.enabled)
        Swag.require(not shown.contactShadows.enabled and not shown.volumetricFog.enabled)
        Swag.require(not shown.tracedReflections.enabled and not shown.solarSky.enabled)
        Swag.require(not shown.screenSpace.reflections.enabled and not shown.screenSpace.diffuse.enabled)
        Swag.require(not shown.autoExposure.enabled and shown.bloom.intensity == 0)
        Swag.require(shown.resolution.maxPixels == settings.resolution.maxPixels)
        Swag.require(shown.resolution.upscaling == settings.resolution.upscaling)
        Swag.require(shown.exposure.scale == settings.exposure.scale)
    }
}

// A mode belongs to the settings it was applied to: two views of one renderer show their own.
#test
{
    var settings: RenderSettings
    settings.setQuality(.High)
    let first  = settings.inMode(.AmbientOcclusion)
    let second = settings.inMode(.Neutral)
    Swag.require(first.screenSpace.debugView == .AmbientOcclusion and second.screenSpace.debugView == .None)
    Swag.require(second.neutralLighting and not first.neutralLighting)
    Swag.require(settings.screenSpace.debugView == .None and not settings.neutralLighting)
}
