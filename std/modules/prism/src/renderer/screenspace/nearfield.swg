#global #[Swag.StrictSafety]
#global internal

using Core

// The screen-space lighting over probes (std.prism.023): the screen measures the near field, the
// probes the rest.
//
// A probe volume holds how geometry hides the light beyond about half its spacing: its rays see it,
// and the Chebyshev visibility of its distances keeps a probe from lighting a point behind it. An
// ambient occlusion searched farther, or diffuse rays that bring their light from farther, would
// count that occlusion a second time on light that already has it, and darken enclosed spaces. Over
// probes, the occlusion searches and the diffuse rays reach half the spacing of the finest cascade
// at most; the composition of their results is unchanged. Coarser cascades, farther from the eye,
// resolve less, so this undercounts the occlusion there.
//
// Within that reach the screen measures which directions nearby geometry blocks, and the probes say
// how bright it is: a diffuse hit brings the probes' light at the hit, seen from the ray's origin,
// rather than the previous frame's light there (`shaders/trace.swg`). That previous light already holds
// the frame's own deficit (the occlusion, the reflections, the hits themselves), which reading it
// back each frame kept in the enclosed views.
const ProbeOcclusionReach = 0.5_f32     // Longest occlusion radius over probes, in probe spacings.
const ProbeDiffuseReach   = 0.5_f32     // Longest diffuse ray over probes, in probe spacings.

// The probe volume of a frame as the screen-space diffuse trace reads it, to light the hits of
// its rays with the probes' light at them: the buffer table entries of its constants and of its
// probe data, zero for none, and the graph resources the trace reads after their updates.
struct ScreenProbes
{
    volume:    u32
    data:      u32
    resources: ProbeResources
    age:       u32     // Frames since the probe layout was initialized.
    gather:    u32     // Observation clock spanning successive layouts.
    edited:    u32     // Frames since the last edit of the lighting, `Swag.U32.Max` while it is animated.
}

// Returns `settings` with its reach limited to the near field of probes `spacing` meters apart.
func nearFieldSettings(settings: ScreenSpaceSettings, spacing: f32)->ScreenSpaceSettings
{
    var result = settings
    result.occlusion.radius = Math.min(settings.occlusion.radius, ProbeOcclusionReach * spacing)
    result.diffuse.distance = Math.min(settings.diffuse.distance, ProbeDiffuseReach * spacing)
    return result
}
