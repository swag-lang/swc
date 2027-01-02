#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The push constants of the passes of the final gather that see the scene, as [[Prism.RayScene]] fills them.
struct GatherPush
{
    scene:   U32x4     // Nodes, vertices, triangles and primitives of the scene.
    world:   U32x4     // Nodes of the instances, instances, materials and frame constants.
    lights:  U32x4     // Emissive triangles, their alias table, punctual lights and the shift of a vertex page.
    pass:    U32x4     // View, depth, normals and probe volume.
    params:  U32x4     // Records, scale and spacing of the probes, probe data and records of the previous frame.
    extra:   U32x4     // For the rays: reflectance, cells of the world, the frame of the cells and their flags.
    history: U32x4     // Previous light of the probes, light that the rays write, camera cut, then the flags.
    meter:   U32x4     // Metered exposure of the previous frame or zero, far probes or zero, their layout and their budget.
}

const GatherHistoryValid = 1_u32     // The previous atlas holds the last frame's result.
const GatherCutTested    = 2_u32     // A camera cut drops the history.

impl GatherPush
{
    // Returns the probe volume that the pass reads.
    mtd const field()->ProbeField => {volume: .pass.w, data: .params.z}

    // Returns whether what the previous frame left still holds.
    mtd const hasHistory()->bool
    {
        let flags = .history.w
        return (flags & GatherHistoryValid) != 0 and
               ((flags & GatherCutTested) == 0 or fetchTexel(.history.z, [0, 0]).x <= 0.5)
    }
}

// A receiver of the gather. A ray of the world has one too, without a normal or a depth.
struct GatherPoint
{
    position:  F32x3
    normal:    F32x3
    pixel:     S32x2
    footprint: f32     // Size of a pixel there.
    depth:     f32     // What the tolerances there are shares of, negative without a surface.
    light:     f32     // Luminance of the irradiance of the probe volume.
}
