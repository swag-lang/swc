#global #[Swag.StrictSafety]
#global public

// What a frame shows of a scene: the picture its settings describe, or one part of it alone.
//
// A mode says what the frame draws, and [[Prism.RenderQuality]] how well: the two are chosen apart. The
// render size, the upscaling, the exposure and the shadows of the settings hold in the modes that
// use them, so that changing the mode never changes the quality level. A mode belongs to the settings of
// one [[Prism.View]]: views of the same renderer show their own modes. Select it with
// [[Prism.RenderSettings.inMode]] when handing the settings to the view.
enum RenderMode
{
    Lit                      // The picture the settings describe.
    Neutral                  // The base colors of the surfaces under a bright, shadow-free camera light, with no screen-space effect, independent of the scene and its exposure.
    DirectLight              // The textured surfaces under the direct light of the scene's lights alone, with the shadows and the fog the settings ask for.
    DirectLightUntextured    // The same light on matte gray surfaces, without the fog. Surfaces that emit keep their glow, and blended ones disappear.
    AmbientOcclusion         // The ambient occlusion alone: no shadows, no indirect light, no reflections, no fog and no glow.
    Overlays                 // No surface: the background, the points, lines and particles of the scene, and the overlays alone, such as a wireframe. A picking frame then finds no surface.
}

impl RenderMode
{
    // Returns the English name of the mode, as the HUD of a view shows it.
    mtd const displayName()->string
    {
        switch me
        {
        case .Lit:                   return "Lit"
        case .Neutral:               return "Neutral lighting"
        case .DirectLight:           return "Direct light"
        case .DirectLightUntextured: return "Direct light, untextured"
        case .AmbientOcclusion:      return "Ambient occlusion"
        case .Overlays:              return "Hidden surfaces"
        }
    }
}

impl RenderSettings
{
    // Returns these settings as a frame shows them in `mode`, and leaves them as they are.
    //
    // It sets [[Prism.RenderSettings.mode]] and turns off every term of the lighting that the mode leaves
    // out, so that the frame pays for no more than what it shows: call it on the settings of the lit
    // picture, which keep what each mode needs. `Lit` turns nothing off.
    mtd const inMode(mode: RenderMode)->RenderSettings
    {
        var result = deref me
        result.mode = mode
        switch #complete mode
        {
        case .Lit, .Neutral, .Overlays:
            break

        case .DirectLight, .DirectLightUntextured:
            result.background                      = .Color
            result.environmentIntensity            = 0
            result.useSceneAtmosphere              = false
            result.headlight                       = 0
            result.solarSky.enabled                = false
            result.globalIllumination.enabled      = false
            result.tracedReflections.enabled       = false
            result.screenSpace.occlusion.enabled   = false
            result.screenSpace.reflections.enabled = false
            result.screenSpace.diffuse.enabled     = false
            result.screenSpace.debugView           = .None
            if mode == .DirectLightUntextured
            {
                result.volumetricFog.enabled = false
                result.bloom.intensity       = 0
            }

        case .AmbientOcclusion:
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

    // Reports whether the frame leaves out the lights of the scene and their exposure.
    internal mtd const isNeutral()->bool => .mode == .Neutral or .mode == .Overlays
}
