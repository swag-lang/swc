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
    params:  U32x4     // Proposals, scale, probe data and state of the history of the light.
    extra:   U32x4     // For the placement: cache of the world gather, its frame, the age of the lighting and the depth tolerance. For the rays: reflectance, cells of the world, their frame and flags.
    history: U32x4     // Previous atlas, then for the placement previous depth, camera cut, flags and the age of the probe volume. For the rays: the atlas that they write.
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

// A receiver of the gather.
struct GatherPoint
{
    position:  F32x3
    normal:    F32x3
    pixel:     S32x2
    footprint: f32     // Size of a pixel there.
    error:     f32     // How little the probe volume knows about it.
    light:     f32     // Luminance of the probe volume, negative without a surface.
}

impl GatherPoint
{
    mtd const place()->GatherPlace => {.position, [.normal.x, .normal.y, .normal.z, .light], .footprint}
}

// The rows of a proposal: receiver, surface, pixel data, history, density, three lighting moments and two bands of directional
// probabilities.
const ProposalRows          = 10_s32
const ProposalSurface       = 1_s32
const ProposalPixel         = 2_s32
const ProposalHistory       = 3_s32
const ProposalDensity       = 4_s32
const ProposalMoments       = 5_s32
const ProposalProbabilities = 8_s32

// Returns the first texel of the proposal of a probe.
func proposalCell(tile: S32x2, slot: u32)->S32x2 => [tile.x * GatherTileProbes + cast(s32, slot), tile.y * ProposalRows]
