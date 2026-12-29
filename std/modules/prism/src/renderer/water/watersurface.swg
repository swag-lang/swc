#global #[Swag.StrictSafety]
#global public

using Core, Core.Math

// Selects the geometry of a [[Prism.WaterSurface]].
enum WaterGeometry
{
    Bounded     // An axis-aligned rectangle for a lake, a river reach or a pool.
    Ocean       // Concentric rings that follow the camera, out to its far clip plane.
}

// Describes a linear beach profile for the advancing breakers of a [[Prism.WaterSurface]].
//
// Use a positive slope with terrain that crosses the water at this shoreline. The scene depth
// controls contact foam and the optical thickness over the actual terrain.
struct WaterShore
{
    public
    {
        origin:   Vector2              // Point on the shoreline in world XZ, in meters.
        offshore: Vector2 = {0, 1}     // Direction in world XZ toward deeper water.
        slope:    f32                  // Depth increase in meters per meter offshore, zero to omit breakers.
        period:   f32     = 4          // Seconds between breakers.
        runup:    f32     = 0.16       // Height of the swash, in meters.
    }
}

// One animated horizontal water body of a [[Prism.RenderView]].
//
// World Y is up and one world unit is one meter. Water is drawn into the HDR scene before
// transparent materials. Its transmission and near-field reflections sample the opaque scene.
// Each body has its own wind, current, optical coefficients and optional shore. Give a river
// reach a bounded rectangle, its current in meters per second, and a short, low swell.
struct WaterSurface
{
    public
    {
        geometry:           WaterGeometry                       // Bounded rectangle or camera-centered ocean.
        center:             Vector2                             // Center of a bounded rectangle in world XZ, in meters.
        halfSize:           Vector2 = {24, 24}                  // Half extent along world X and Z, positive for a bounded body.
        elevation:          f32                                 // Mean surface height in world Y, in meters.
        wind:               Vector2 = {1, 0}                    // Direction of the main swell in world XZ. Zero uses world +X.
        current:            Vector2                             // Surface velocity in world XZ, in meters per second.
        wavelength:         f32     = 14                        // Wavelength of the longest swell, in meters, positive.
        waveHeight:         f32     = 0.32                      // Amplitude scale in meters, zero for still geometry.
        absorption:         Vector3 = {0.33, 0.089, 0.042}      // Linear RGB absorption coefficients per meter, nonnegative.
        scattering:         Vector3 = {0.020, 0.049, 0.055}     // Linear RGB scattering coefficients per meter, nonnegative.
        roughness:          f32     = 0.072                     // Perceptual surface roughness in [0, 1].
        foam:               f32     = 1                         // Coverage multiplier for bubbles, crest foam and swash, nonnegative.
        reflectionDistance: f32     = 32                        // Maximum screen reflection distance, in meters, zero for environment only.
        simulation:         ShallowWaterFrame                   // Borrowed simulated height, wet depth, foam and velocity on the renderer's device.
        shore:              WaterShore                          // Bathymetric slope and swash of an optional straight beach.
        rippleStrength:     f32     = 1                         // Scale of the capillary slopes, zero for a smooth surface.
        breaker:            WaterBreaker                        // Optional plunging deformation of the simulated surface.
        turbidity:          f32                                 // Beam attenuation from suspended matter, in inverse meters, nonnegative.
        turbidityTint:      Vector3 = {0.64, 0.56, 0.40}        // Single-scattering albedo of suspended matter, as linear RGB channels in [0, 1].
    }
}

internal impl WaterSurface
{
    mtd const validate() fail
    {
        try .breaker.validate()

        let values = [.center.x, .center.y, .halfSize.x, .halfSize.y, .elevation, .wind.x, .wind.y,
                      .current.x, .current.y, .wavelength, .waveHeight, .absorption.x, .absorption.y, .absorption.z,
                      .scattering.x, .scattering.y, .scattering.z, .roughness, .foam, .reflectionDistance, .rippleStrength,
                      .turbidity, .turbidityTint.x, .turbidityTint.y, .turbidityTint.z,
                      .shore.origin.x, .shore.origin.y, .shore.offshore.x, .shore.offshore.y, .shore.slope, .shore.period, .shore.runup]
        for value in values where not Math.isFinite(value)
        {
            fail Errors.BadParameterError{"water surface parameters need finite values"}
        }

        if .geometry != .Bounded and .geometry != .Ocean
        {
            fail Errors.BadParameterError{"water geometry accepts bounded surfaces or an ocean"}
        }

        if (.geometry == .Bounded and (.halfSize.x <= 0 or .halfSize.y <= 0)) or
           .wavelength <= 0 or
           .shore.period <= 0
        {
            fail Errors.BadParameterError{"water needs positive dimensions, wavelength and breaker period"}
        }

        if .turbidity < 0 or
           .turbidityTint.x < 0 or
           .turbidityTint.x > 1 or
           .turbidityTint.y < 0 or
           .turbidityTint.y > 1 or
           .turbidityTint.z < 0 or
           .turbidityTint.z > 1
        {
            fail Errors.BadParameterError{"water needs nonnegative turbidity and turbidity tint channels from 0 to 1"}
        }

        if .waveHeight < 0 or
           .foam < 0 or
           .rippleStrength < 0 or
           .reflectionDistance < 0 or
           .roughness < 0 or
           .roughness > 1 or
           .absorption.x < 0 or
           .absorption.y < 0 or
           .absorption.z < 0 or
           .scattering.x < 0 or
           .scattering.y < 0 or
           .scattering.z < 0 or
           .shore.slope < 0 or
           .shore.runup < 0 or
           (.shore.slope > 0 and .shore.offshore.lengthSquared() < 1e-8)
        {
            fail Errors.BadParameterError{"water needs nonnegative optical and wave parameters, roughness from 0 to 1 and a direction for a sloped shore"}
        }
    }
}
