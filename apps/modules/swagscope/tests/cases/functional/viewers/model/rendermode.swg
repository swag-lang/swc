#global private

using Core

// Returns the settings of the model viewer for `settings` at `quality`, over the options of that level.
func shownSettings(settings: Viewers.Model.ViewerSettings, quality: Prism.RenderQuality, view = Prism.ScreenSpaceDebugView.None)->Prism.RenderSettings
{
    var base: Prism.RenderSettings
    base.setQuality(quality)
    return Viewers.Model.renderSettings(base, ref settings, false, view)
}

// The neutral lighting and the wireframe strip the lighting to the surfaces, the occlusion keeps
// itself alone, and the lit model keeps the quality level it was given.
#test
{
    let lit = shownSettings({}, .High)
    Swag.require(not lit.neutralLighting and lit.screenSpace.debugView == .None and lit.shadows.enabled)

    let neutral = shownSettings({neutralLighting: true}, .High)
    Swag.require(neutral.neutralLighting and neutral.screenSpace.debugView == .None)

    let wires = shownSettings({wireframeVisible: true}, .High)
    Swag.require(wires.neutralLighting and wires.screenSpace.debugView == .None)

    // Alone, the wireframe has neither surface nor sky under it; hidden, it leaves the surfaces.
    let alone = shownSettings({wireframeVisible: true, wireframeOnly: true}, .High)
    Swag.require(alone.hideSurfaces and alone.neutralLighting and not wires.hideSurfaces)
    Swag.require(alone.background == .Color and wires.background == .Environment)
    Swag.require(not shownSettings({wireframeOnly: true}, .High).hideSurfaces)

    let occlusion = shownSettings({}, .High, .AmbientOcclusion)
    Swag.require(not occlusion.neutralLighting and occlusion.screenSpace.debugView == .AmbientOcclusion)
    Swag.require(occlusion.screenSpace.occlusion.enabled and
                 not occlusion.shadows.enabled and
                 not occlusion.globalIllumination.enabled)

    // Another buffer of the renderer keeps the lit model, and the wireframe does not hide it.
    let normals = shownSettings({wireframeVisible: true, wireframeOnly: true}, .High, .Normals)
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
        Swag.require(shownSettings({wireframeVisible: true}, quality).resolution.maxPixels == lit.resolution.maxPixels)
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

// The menu offers the four quality levels, then the four pictures, each under its own name.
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

    Swag.require(names.count == 8 and lit == 4)
    Swag.require(Viewers.Model.RenderModes[4].mode == .Neutral)
    Swag.require(Viewers.Model.RenderModes[5].mode == .Wireframe)
    Swag.require(Viewers.Model.RenderModes[6].mode == .WireframeOnly)
    Swag.require(Viewers.Model.RenderModes[7].mode == .AmbientOcclusion)
}

// The switch of the wireframe always draws it over the surfaces, whatever the mode before.
#test
{
    var settings = Viewers.Model.ViewerSettings{wireframeVisible: true, wireframeOnly: true}
    Swag.require(settings.showsWireframeAlone())
    settings.setOn(.Wireframe, false)
    Swag.require(not settings.wireframeVisible and not settings.showsWireframeAlone())
    settings.setOn(.Wireframe, true)
    Swag.require(settings.wireframeVisible and not settings.showsWireframeAlone())
}
