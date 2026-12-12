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
const ProbeOcclusionReach = 0.5_f32     // Longest occlusion radius over probes, in probe spacings.
const ProbeDiffuseReach   = 0.5_f32     // Longest diffuse ray over probes, in probe spacings.

// Returns `settings` with its reach limited to the near field of probes `spacing` meters apart.
func nearFieldSettings(settings: ScreenSpaceSettings, spacing: f32)->ScreenSpaceSettings
{
    var result = settings
    result.occlusion.radius = Math.min(settings.occlusion.radius, ProbeOcclusionReach * spacing)
    result.diffuse.distance = Math.min(settings.diffuse.distance, ProbeDiffuseReach * spacing)
    return result
}
