#global public

using Core, Core.Math

// What a debug view of the probe volume shows over the frame.
enum ProbeDebugView
{
    None                // Nothing.
    Probes              // A sphere at each probe, shaded with the irradiance it stores.
    IrradianceAtlas     // The irradiance atlas of every cascade, over the frame.
    VisibilityAtlas     // The mean distance of the visibility atlas of every cascade, over the frame.
    ProbeState          // Spheres colored by the availability of their irradiance.
    InstanceBvh         // The world-space bounds of the software instance hierarchy.
}

// How a [[Prism.Renderer]] lights a scene with ray-traced global illumination.
//
// Diffuse indirect light comes from volumes of irradiance probes around the camera, after Dynamic
// Diffuse Global Illumination (Majercik et al., 2019 and 2021). Each cascade is a grid of
// `probeCounts` probes. With `probeSpacing` zero, the renderer concentrates the finest grid
// on surfaces in view, between one centimeter and one meter per cell. With three or more grids
// the last grid expands to reach distant surfaces. A positive value fixes the finest spacing
// in meters and each successive grid doubles it. The grids are centered
// on the scene on axes where it fits, or scrolled by whole probes along larger axes as the
// camera moves. A frame traces `raysPerProbe` rays from
// as many probes as `rayBudget` allows against the ray tracing scene: first the probes that just
// entered the volume, then those whose light changed, then the others in turn; a probe in open
// space or inside a wall traces only the few fixed rays that tell when it wakes up, and costs only
// those. Their hits are shaded with the direct light and the probes themselves, which gives every
// further bounce. The blend raises `hysteresis` to the number of frames since the previous
// update. For settled irradiance the exponent approaches the square root of that interval,
// so a single late batch contributes less noise. New probes and changes in lighting shorten
// the history. Points outside every cascade keep the environment's diffuse light.
//
// Probes that stay in a scrolling grid keep their maps. The renderer can also reserve
// atlas slots for probes just outside the active grids, so they keep their maps when
// they return. Automatic spacing uses that reserve on supported atlas sizes. For fixed
// spacing, enable it with `retainScrolledProbes`.
//
// A primitive the renderer streams ([[Prism.ImportOptions.deferMeshBuffers]]) is traced through a
// fixed proxy level of detail: the coarsest cooked level whose error, scaled by its largest
// placement in the scene, stays below `proxyError` times the initial scene spacing, chosen when its levels
// are known. Probes integrate over their spacing, so finer geometry changes nothing they resolve,
// and a level that does not follow the camera keeps their history steady. The proxy stays
// resident whatever the camera sees, and counts as a fixed cost of
// [[Prism.Renderer.setMeshMemoryBudget]]; traced reflections and emissive lights see it too.
//
// The volumes trace rigid geometry in Prism's BVH in compute shaders. Skinned and morphed surfaces
// receive the probes' light, and their current pose contributes through screen-space lighting when
// enabled. They need storage buffers and storage textures ([[Prism.DeviceFeatures.storageBuffers]]
// and [[Prism.DeviceFeatures.storageTextures]]).
// Hardware ray queries accelerate the trace when available; the software BVH is much slower, so
// lower [[Prism.GlobalIlluminationSettings.rayBudget]] on devices without them.
struct GlobalIlluminationSettings
{
    public
    {
        #[AppliesOnLoad, Gui.Properties.Description("Applies when a scene is next loaded.")]
        enabled: bool     // Whether probes give the diffuse indirect light, where the device traces rays.
        #[AppliesOnLoad, Gui.Properties.Description("Zero adapts to visible surfaces. A positive value sets the spacing in meters. Applies when a scene is next loaded.")]
        probeSpacing: f32                       // Finest spacing in meters, or zero to adapt to the view.
        probeCounts:  [3] u32 = [16, 8, 16]     // Probes of each cascade along X, Y and Z, from two to 64 each.
        cascades:     u32     = 3               // Cascades, from one to four.
        raysPerProbe: u32     = 128             // Rays a probe traces when it updates, from 64 to 256, a multiple of 32.
        rayBudget:    u32     = 131072          // Rays traced per frame, across the cascades: new probes first, then those whose light changed, then the others in turn; an inactive probe costs its 32 fixed rays.
        hysteresis:   f32     = 0.995           // Base fraction of history retained per frame, from zero to below one. Settled irradiance ages more slowly between updates.
        bias:         f32     = 0.3             // Normal offset for probe visibility, as a fraction of the finest spacing.
        #[AppliesOnLoad, Gui.Properties.Description("Applies when a scene is next loaded.")]
        proxyError:           f32 = 0.5          // Proxy error as a fraction of the initial spacing, before the grid adapts to the view.
        intensity:            f32 = 1            // Scale of the indirect light, one for physically consistent light.
        debugView:            ProbeDebugView     // What a debug view shows.
        useRadianceCache:     bool               // Enables the experimental world-space bounce cache.
        retainScrolledProbes: bool               // Reserves atlas slots for returning probes with fixed spacing, when layout and device limits allow.
        unboundedLightSamples: u32               // Maximum lamps drawn from large sets of unbounded local lights per non-fixed probe hit. Zero evaluates every candidate.
    }
}
