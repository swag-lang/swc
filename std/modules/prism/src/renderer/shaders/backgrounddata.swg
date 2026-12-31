#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

struct BackgroundPush
{
    frame:      u32
    atmosphere: u32      // Buffer table entry, or zero to draw the environment panorama.
}

// The visible atmosphere, separate from the prefiltered environment that lights surfaces.
struct AtmosphereConstants
{
    toward:       [2] F32x4    // Light directions toward the source, then whether the slot is present.
    radiance:     [2] F32x4    // Authored light radiance scaled to the sky model.
    zenith:       [2] F32x4    // Perez normalization per source.
    distribution: [5] F32x4   // Perez coefficients for x, y and luminance.
    enabled:      u32         // Whether a view draws the authored atmosphere.
}
