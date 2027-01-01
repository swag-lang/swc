#global #[Swag.StrictSafety]
#global private

using Core

// Returns the settings of the model viewer for `settings` at `quality`, over the options of that level.
func shownSettings(settings: Viewers.Model.ViewerSettings, quality: Prism.RenderQuality, view = Prism.ScreenSpaceDebugView.None)->Prism.RenderSettings
{
    var base: Prism.RenderSettings
    base.setQuality(quality)
    return Viewers.Model.renderSettings(base, ref settings, false, view)
}

// The neutral lighting strips the lighting to the surfaces, the occlusion keeps
// itself alone, and the lit model keeps the quality level it was given.
#test
{
    let lit = shownSettings({}, .High)
    Swag.require(lit.mode == .Lit and lit.screenSpace.debugView == .None and lit.shadows.enabled)

    let neutral = shownSettings({mode: .Neutral}, .High)
    Swag.require(neutral.mode == .Neutral and neutral.screenSpace.debugView == .None)

    // The direct light keeps the shadows of the level, and no sky lights the surfaces.
    let textured = shownSettings({mode: .DirectLight}, .High)
    Swag.require(textured.mode == .DirectLight and not textured.globalIllumination.enabled and textured.environmentIntensity == 0)
    Swag.require(textured.resolution.maxPixels == lit.resolution.maxPixels)

    let direct = shownSettings({mode: .DirectLightUntextured}, .High)
    Swag.require(direct.mode == .DirectLightUntextured and direct.shadows.enabled == lit.shadows.enabled)
    Swag.require(not direct.globalIllumination.enabled and direct.environmentIntensity == 0)

    let occlusion = shownSettings({}, .High, .AmbientOcclusion)
    Swag.require(occlusion.mode == .AmbientOcclusion and occlusion.screenSpace.debugView == .AmbientOcclusion)
    Swag.require(occlusion.screenSpace.occlusion.enabled and
                 not occlusion.shadows.enabled and
                 not occlusion.globalIllumination.enabled)

    // Another buffer of the renderer keeps the lit model.
    let normals = shownSettings({}, .High, .Normals)
    Swag.require(normals.mode == .Lit and normals.screenSpace.debugView == .Normals)
}

// The pictures that are not the lit model do not depend on the quality level: each level keeps the
// render size it sets, whatever the picture.
#test
{
    for quality in [Prism.RenderQuality.Low, .Medium, .High, .UltraHigh]
    {
        let lit = shownSettings({}, quality)
        Swag.require(shownSettings({mode: .Neutral}, quality).resolution.maxPixels == lit.resolution.maxPixels)
        Swag.require(shownSettings({}, quality, .AmbientOcclusion).resolution.maxPixels == lit.resolution.maxPixels)
    }

    Swag.require(shownSettings({}, .Low).resolution.maxPixels != shownSettings({}, .UltraHigh).resolution.maxPixels)
}

// Two views show their own picture: the settings of one do not reach the settings of the other.
#test
{
    let first  = shownSettings({}, .High, .AmbientOcclusion)
    let second = shownSettings({mode: .Neutral}, .High)
    let third  = shownSettings({}, .High)
    Swag.require(first.screenSpace.debugView == .AmbientOcclusion and first.mode == .AmbientOcclusion)
    Swag.require(second.mode == .Neutral and second.screenSpace.debugView == .None)
    Swag.require(third.mode == .Lit and third.screenSpace.debugView == .None and third.shadows.enabled)
}

// The render modes and the quality levels are two lists of distinct names.
#test
{
    var names: Array!{string}
    for choice in Viewers.Model.RenderModes
    {
        Swag.require(not Slice.contains(names.toSlice(), choice.name))
        names.add(choice.name)
        Swag.require(Viewers.Model.renderModeLabel(choice.mode).count != 0)
    }

    for choice in Viewers.Model.QualityChoices
    {
        Swag.require(not Slice.contains(names.toSlice(), choice.name))
        names.add(choice.name)
        Swag.require(Viewers.Model.qualityLabel(choice.quality).count != 0)
    }

    Swag.require(names.count == 9)
}
