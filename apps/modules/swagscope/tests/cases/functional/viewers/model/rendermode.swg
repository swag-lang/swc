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
    Swag.require(not lit.neutralLighting and lit.screenSpace.debugView == .None and lit.shadows.enabled)

    let neutral = shownSettings({neutralLighting: true}, .High)
    Swag.require(neutral.neutralLighting and neutral.screenSpace.debugView == .None)

    // The direct light keeps the shadows of the level, and no sky lights the surfaces.
    let direct = shownSettings({directLighting: true}, .High)
    Swag.require(direct.directLightOnly and not direct.neutralLighting and direct.shadows.enabled == lit.shadows.enabled)
    Swag.require(not direct.globalIllumination.enabled and direct.environmentIntensity == 0)

    let occlusion = shownSettings({}, .High, .AmbientOcclusion)
    Swag.require(not occlusion.neutralLighting and occlusion.screenSpace.debugView == .AmbientOcclusion)
    Swag.require(occlusion.screenSpace.occlusion.enabled and
                 not occlusion.shadows.enabled and
                 not occlusion.globalIllumination.enabled)

    // Another buffer of the renderer keeps the lit model.
    let normals = shownSettings({}, .High, .Normals)
    Swag.require(not normals.neutralLighting and not normals.hideSurfaces and normals.screenSpace.debugView == .Normals)
}

// The pictures that are not the lit model do not depend on the quality level: each level keeps the
// render size it sets, whatever the picture.
#test
{
    for quality in [Prism.RenderQuality.Low, .Medium, .High, .UltraHigh]
    {
        let lit = shownSettings({}, quality)
        Swag.require(shownSettings({neutralLighting: true}, quality).resolution.maxPixels == lit.resolution.maxPixels)
        Swag.require(shownSettings({}, quality, .AmbientOcclusion).resolution.maxPixels == lit.resolution.maxPixels)
    }

    Swag.require(shownSettings({}, .Low).resolution.maxPixels != shownSettings({}, .UltraHigh).resolution.maxPixels)
}

// Two views show their own picture: the settings of one do not reach the settings of the other.
#test
{
    let first  = shownSettings({}, .High, .AmbientOcclusion)
    let second = shownSettings({neutralLighting: true}, .High)
    let third  = shownSettings({}, .High)
    Swag.require(first.screenSpace.debugView == .AmbientOcclusion and not first.neutralLighting)
    Swag.require(second.neutralLighting and second.screenSpace.debugView == .None)
    Swag.require(not third.neutralLighting and third.screenSpace.debugView == .None and third.shadows.enabled)
}

// The menu offers the four quality levels, then the three pictures, each under its own name.
#test
{
    var names: Array!{string}
    var lit = 0
    for choice in Viewers.Model.RenderModes
    {
        Swag.require(not Slice.contains(names.toSlice(), choice.name))
        names.add(choice.name)
        lit += choice.mode == .Lit ? 1 : 0
        Swag.require(Viewers.Model.renderModeChoiceLabel(choice).count != 0)
    }

    Swag.require(names.count == 7 and lit == 4)
    Swag.require(Viewers.Model.RenderModes[4].mode == .Neutral)
    Swag.require(Viewers.Model.RenderModes[5].mode == .DirectLight)
    Swag.require(Viewers.Model.RenderModes[6].mode == .AmbientOcclusion)
}
