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
        Swag.require(not settings.volumetricFog.enabled)
    }
}

// Every transition has the same budgets as a fresh preset, including the values
// the temporal upscaler and diagnostic views use when native effects are off.
#test
{
    let presets   = [RenderQuality.Low, .Medium, .High, .UltraHigh]
    let widths    = [960_u32, 1280, 1920, 2560]
    let fogTiles  = [16_u32, 16, 16, 8]
    let fogSlices = [32_u32, 48, 64, 128]
    let fogLights = [0_u32, 4, 8, 16]
    for previous in presets
    {
        for quality, index in presets
        {
            var settings: RenderSettings
            settings.resolution.dynamic = true
            settings.setQuality(previous)
            settings.setQuality(quality)
            let screen  = settings.screenSpace
            let samples = 1_u32 << cast(u32, index)
            Swag.require(settings.resolution.dynamic)
            Swag.require(settings.resolution.maxPixels == widths[index] * widths[index] / 16 * 9)
            Swag.require(settings.samples == samples and screen.diffuse.samples == samples)
            Swag.require(settings.globalIllumination.rayBudget == 16384 * samples)
            Swag.require(screen.antiAliasing.clipGamma == (quality == .UltraHigh ? 0.8_f32 : 1))
            Swag.require(screen.reflections.samples == (quality == .Low ? 2 : samples))
            Swag.require((screen.reflections.resolution == .Full) == (quality == .UltraHigh))
            Swag.require((screen.occlusion.resolution == .Full) == (quality == .UltraHigh))
            Swag.require((settings.contactShadows.resolution == .Full) == (quality == .UltraHigh))
            Swag.require(settings.shadows.enabled == (quality != .Low))
            Swag.require(settings.shadows.softShadows == (index >= 2))
            Swag.require(not settings.volumetricFog.enabled)
            Swag.require(settings.volumetricFog.tileSize == fogTiles[index])
            Swag.require(settings.volumetricFog.slices == fogSlices[index])
            Swag.require(settings.volumetricFog.localLights == fogLights[index])
            Swag.require(settings.volumetricFog.localShadows == (index >= 2))
            Swag.require((settings.volumetricFog.noiseStrength > 0) == (quality != .Low))
        }
    }
}

// A frame at native size uses only the preset's native AA. Below native
// resolution a single temporal reconstruction replaces it at every tier.
#test
{
    for quality in [RenderQuality.Low, .Medium, .High, .UltraHigh]
    {
        var device: RecordingDevice
        let gpu:    IDevice = ref device
        var renderer        = expect Renderer.create(gpu)
        renderer.settings.setQuality(quality)
        renderScreenSpace(ref device, ref renderer, 2, 64, 48)
        let advanced = quality == .High or quality == .UltraHigh
        Swag.require(livePasses(ref renderer, "anti-aliasing") == (advanced ? 1 : 0))
        Swag.require(livePasses(ref renderer, "temporal upscale") == 0)
        Swag.require(livePasses(ref renderer, "diffuse trace") == 1)
        Swag.require(livePasses(ref renderer, "reflection trace") == (quality == .Low ? 0 : 1))
        Swag.require(livePasses(ref renderer, "ambient occlusion") == (quality == .Low ? 0 : 1))
        Swag.require(livePasses(ref renderer, "volumetric fog") == 0)
        Swag.require(livePasses(ref renderer, "volumetric fog composite") == 0)

        renderer.settings.resolution.maxScale = 0.5
        renderScreenSpace(ref device, ref renderer, 2, 64, 48)
        Swag.require(livePasses(ref renderer, "anti-aliasing") == 0)
        Swag.require(livePasses(ref renderer, "temporal upscale") == 1)
        Swag.require(livePasses(ref renderer, "sharpen") == 1)
    }
}
