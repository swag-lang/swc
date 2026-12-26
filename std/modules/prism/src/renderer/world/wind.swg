#global public

using Core, Core.Math

// A world-space velocity field shared by vegetation, grooms and other effects.
// Time is supplied by the caller so simulations and replays can sample the same field.
struct WindField
{
    public
    {
        velocity:       Vector3      // Mean world-space air velocity in meters per second.
        gustSpeed:      f32          // Largest longitudinal departure from the mean speed, in meters per second.
        gustPeriod:     f32 = 6      // Time in seconds for the main gust wave to repeat at a fixed point.
        gustWavelength: f32 = 24     // Meters between the main gust crests along the mean direction.
    }
}

impl WindField
{
    // Samples the air velocity in meters per second at an absolute world position and time.
    // A nonzero gust needs a nonzero mean direction. Invalid settings or non-finite inputs fail.
    mtd const sample(worldPosition: Vector3, seconds: f64)->Vector3 fail
        => try .sample(worldPosition.x, worldPosition.y, worldPosition.z, seconds)

    // Samples the same field with double-precision coordinates for large worlds.
    mtd const sample(x, y, z, seconds: f64)->Vector3 fail
    {
        if not .isValid() or
           not Math.isFinite(x) or
           not Math.isFinite(y) or
           not Math.isFinite(z) or
           not Math.isFinite(seconds)
        {
            fail Errors.BadParameterError{"Wind sampling needs finite inputs and valid gust settings"}
        }

        return .sampleFinite(x, y, z, seconds)
    }
}

internal impl WindField
{
    mtd const isValid()->bool
    {
        let square = .velocity.lengthSquared()
        let peak   = Math.sqrt(square) + .gustSpeed * 1.25
        return Math.isFinite(peak * peak) and
               .velocity.isFinite() and
               Math.isFinite(square) and
               Math.isFinite(.gustSpeed) and
               .gustSpeed >= 0 and
               (.gustSpeed == 0 or square > 0) and
               Math.isFinite(.gustPeriod) and
               .gustPeriod > 0 and
               Math.isFinite(.gustWavelength) and
               .gustWavelength > 0
    }

    mtd const sampleFinite(x, y, z, seconds: f64)->Vector3
    {
        if .gustSpeed == 0
        {
            return .velocity
        }

        let direction   = .velocity.normalized()
        let across      = Vector3{-direction.z, 0, direction.x}
        let along       = (x * direction.x + y * direction.y + z * direction.z) / .gustWavelength
        let lateral     = (x * across.x + z * across.z) / (.gustWavelength * 1.7_f64)
        let elapsed     = seconds / .gustPeriod
        let timeCycles  = Math.isFinite(elapsed) ? elapsed - Math.floor(elapsed) : 0
        let alongCycles = Math.isFinite(along) ? along - Math.floor(along) : 0
        let sideCycles  = Math.isFinite(lateral) ? lateral - Math.floor(lateral) : 0
        let phase       = cast(f32, (alongCycles - timeCycles) * Math.ConstF64.TwoPi)
        let sidePhase   = cast(f32, sideCycles * Math.ConstF64.TwoPi)
        let gust        = 0.73 * Math.sin(phase) + 0.27 * Math.sin(phase * 2 + sidePhase + 0.7)
        let eddy        = 0.24 * Math.sin(phase * 2 - sidePhase - 0.65)
        return .velocity + .gustSpeed * (direction * gust + across * eddy)
    }
}

impl RenderWorld
{
    // Replaces the world's wind field between frames. Invalid settings leave the field unchanged.
    mtd setWind(field: WindField) fail
    {
        if not field.isValid()
        {
            fail Errors.BadParameterError{"The wind needs finite velocity and gust settings with positive scales"}
        }

        .windField = field
    }

    // Returns a snapshot of the wind field to pass to effects or simulations.
    mtd const wind()->WindField => .windField
}
