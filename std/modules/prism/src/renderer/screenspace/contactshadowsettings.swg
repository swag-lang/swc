#global public

// Quality and range of short screen-space shadows cast by one selected scene directional light.
struct ContactShadowSettings
{
    public
    {
        enabled:     bool = true     // Whether the contact-shadow pass runs.
        resolution:  ScreenSpaceResolution = .Half     // Full or half the frame width and height.
        maxDistance: f32  = 0.3      // Upper bound on the distance traced toward the light, in meters.
        thickness:   f32  = 0.02     // Depth tolerance for a screen-space hit, in meters.
        samples:     u32  = 8        // Depth samples along each ray, from 1 to 24.
        strength:    f32  = 0.7      // Darkening at a hit, from 0 to 1.
        viewFraction: f32 = 0.4     // Fraction of the visible height at the receiver, clamped to [0, 1]. Zero uses `maxDistance` alone.
    }
}
