#global if #command == Swag.CompilerCommand.Test
#global private

// The quality presets preserve both indirect-lighting paths even when reducing their budgets.
#test
{
    var settings: RenderSettings
    for quality in [RenderQuality.UltraHigh, .Low, .Medium, .High]
    {
        settings.setQuality(quality)
        Swag.require(settings.globalIllumination.enabled and settings.globalIllumination.rayBudget > 0)
        Swag.require(settings.screenSpace.enabled and settings.screenSpace.diffuse.enabled)
        Swag.require(settings.screenSpace.occlusion.enabled == (quality != .Low))
        Swag.require(settings.bloom.intensity == 0.025 and settings.autoExposure.enabled)
        Swag.require(settings.contactShadows.enabled == (quality != .Low))
    }
}
