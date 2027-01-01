#global #[Swag.StrictSafety]
#global public

// What a frame shows of a scene: the picture its settings describe, or one part of it alone.
//
// A mode changes what the frame draws, not how large it renders: the render size, the upscaling
// and the exposure of the settings hold in every mode, so that the quality level a reader chose
// stays what it was. A mode belongs to the settings of one [[Prism.View]]: views of the same
// renderer show their own modes. Apply it with [[Prism.RenderSettings.inMode]] when handing the
// settings to the view.
enum RenderMode
{
    Lit         // The picture the settings describe.
    Neutral     // The base colors of the surfaces under a bright, shadow-free camera light, with no screen-space effect.
    DirectLight          // The direct light of the scene's lights alone on plain gray surfaces, with the shadows the settings ask for.
    AmbientOcclusion     // The ambient occlusion alone: no shadows, no indirect light, no reflections, no fog and no glow.
    Overlays             // No surface: the background, the points and lines of the scene, and the overlays alone, such as a wireframe.
}

impl RenderSettings
{
    // Returns these settings as a frame shows them in `mode`, and leaves them as they are.
    //
    // `Lit` returns the settings unchanged. `Neutral` turns on [[Prism.RenderSettings.neutralLighting]].
    // `DirectLight` turns on [[Prism.RenderSettings.directLightOnly]] and turns off the indirect light, the
    // reflections, the fog, the sky and the glow. `AmbientOcclusion` turns off every term of the lighting but the ambient occlusion, which it
    // turns on, so that the frame pays for no more than what it shows. `Overlays` turns on
    // [[Prism.RenderSettings.hideSurfaces]], with the neutral lighting, which leaves out every
    // effect that nothing would show. Whatever the mode, the
    // render size, the upscaling and the exposure are those of the settings.
    mtd const inMode(mode: RenderMode)->RenderSettings
    {
        var result = deref me
        switch #complete mode
        {
        case .Lit:
            break

        case .Neutral:
            result.neutralLighting = true

        case .DirectLight:
            result.neutralLighting                 = false
            result.directLightOnly                 = true
            result.globalIllumination.enabled      = false
            result.volumetricFog.enabled           = false
            result.tracedReflections.enabled       = false
            result.screenSpace.occlusion.enabled   = false
            result.screenSpace.reflections.enabled = false
            result.screenSpace.diffuse.enabled     = false
            result.screenSpace.debugView           = .None
            result.environmentIntensity            = 0
            result.bloom.intensity                 = 0

        case .Overlays:
            result.neutralLighting = true
            result.hideSurfaces    = true

        case .AmbientOcclusion:
            result.neutralLighting                 = false
            result.shadows.enabled                 = false
            result.globalIllumination.enabled      = false
            result.contactShadows.enabled          = false
            result.volumetricFog.enabled           = false
            result.tracedReflections.enabled       = false
            result.solarSky.enabled                = false
            result.autoExposure.enabled            = false
            result.bloom.intensity                 = 0
            result.screenSpace.enabled             = true
            result.screenSpace.occlusion.enabled   = true
            result.screenSpace.reflections.enabled = false
            result.screenSpace.diffuse.enabled     = false
            result.screenSpace.debugView           = .AmbientOcclusion
        }

        return result
    }
}
