#global public

using Core, Core.Math

// Maps the high-dynamic-range scene colors of a frame to the range a display shows.
enum ToneMapper
{
    PbrNeutral     // Khronos PBR Neutral: base colors under neutral light show as authored, highlights roll off.
    Aces           // ACES filmic curve fitted by Stephen Hill, as the glTF Sample Viewer applies it.
    Clamp          // No curve: colors above one are clipped, for checking linear values.
}

// The exposure of a camera: the factor that scene radiance is multiplied by before tone mapping.
//
// A scale of one shows scene values as they are, which suits the relative light units of the
// renderer's default lighting. [[Prism.Exposure.fromCamera]] and [[Prism.Exposure.fromEv100]]
// derive the scale from a physical camera, for scenes lit in photometric units, with the
// saturation-based sensitivity model of ISO 12232 used by Frostbite and Filament.
struct Exposure
{
    public scale: f32 = 1     // Factor applied to scene radiance, positive.
}

impl Exposure
{
    // Returns the exposure of a camera with an aperture of f-number `aperture`, a shutter open
    // for `shutterTime` seconds, and an ISO `sensitivity`.
    func fromCamera(aperture, shutterTime, sensitivity: f32)->Exposure
    {
        let ev100 = Math.log2(aperture * aperture / shutterTime * 100 / sensitivity)
        return fromEv100(ev100)
    }

    // Returns the exposure of a camera set to the exposure value `ev100`, at ISO 100.
    //
    // Bright sunlight takes about 15, an indoor scene about 7.
    func fromEv100(ev100: f32)->Exposure => {1 / (1.2 * Math.exp2(ev100))}

    // Returns the exposure value at ISO 100 that gives this scale.
    mtd const ev100()->f32 => Math.log2(1 / (1.2 * .scale))

    // Returns this exposure brightened by `stops`, or darkened when `stops` is negative.
    mtd const compensated(stops: f32)->Exposure => {.scale * Math.exp2(stops)}
}

// How a [[Prism.Renderer]] turns the light of a scene into display colors.
struct RenderSettings
{
    public
    {
        exposure:   Exposure                       // Camera exposure applied to scene radiance.
        toneMapper: ToneMapper = .PbrNeutral       // Curve from exposed radiance to display range.
        samples:    u32 = 4                        // Samples per pixel of the scene color, for anti-aliasing.
        shadows:    ShadowSettings                 // Shadows of the scene's lights.
    }
}
