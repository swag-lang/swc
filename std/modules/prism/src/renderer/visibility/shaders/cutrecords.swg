#global internal
#global namespace Shading

// What the culling of the instances and the cut of the hierarchies of clusters share: the records of a frame, which start at any
// word of a buffer, and the test against the depth pyramid.

// No bucket, gate or mesh.
const CutNone = 0xFFFFFFFF_u32

// The camera of a frame and where the rest is, as words of the buffer of the views or of the cut buffer.
struct CutFrame
{
    eye:           [3] f32
    isPerspective: u32
    direction:     [3] f32     // Of view, without a perspective.
    lateClassic:   u32     // Bucket offset of late classic draws, or zero.
    toClip:        [16] f32     // Rows of the transform from world to clip.
    lodEye:        [3] f32      // Eye that the views of the hierarchies measure from,
    pixels:        f32          // pixels that one unit covers at a distance of one,
    error:         f32          // and pixels that the error of a drawn cluster can cover.
    pool:          u32          // Values of the seeded views of the camera,
    poolWords:     u32
    seedBits:      u32     // their visibility,
    seedSlot:      u32     // and its words for an instance slot.
    shadows:       u32     // Records of the seeded shadow views.
    resolved:      u32     // Resolved views,
    queue:         u32     // and the work queue, in the cut buffer.
    queueSize:     u32
    casterPool:    u32     // Values of the seeded casters.
    casterWords:   u32
    cameraRuns:    u32     // Counts of the room that the gated primitives of the camera reserved, unmirrored then mirrored.
    primitives:    u32     // Seeding of each primitive,
    buckets:       u32     // and the buckets.
    gatedSeeds:    u32     // Seeds that the gated views can take,
    gatedPool:     u32     // and words of the values of the camera.
    cosine:        f32     // Of the widest angle between the direction of view and what the camera sees.
    classicHistory: u32    // Classic levels drawn in this camera, indexed by slot and primitive.
    classicStride:  u32    // Words of the history of each slot, zero when disabled.
    cullTable:      u32    // Instance flags, which include the slot generation.
    hysteresis:     f32
}

// A view of a hierarchy, as the CPU writes it for an instance that it queues.
struct CutView
{
    planes: [24] f32     // Planes of the frustum in the space of the primitive: normal, then distance.
    model:  [16] f32     // Rows of the transform.
    depth:  [4] f32      // Direction of the view, then the cosine of its widest angle, or the clip w of a point for a shadow view.
    eye:    [3] f32
    pixels: f32
    scale:  f32
    error:  f32
    mesh:   u32     // Its hierarchy in the tables.
    flags:  u32
    values: u32     // Value of each group, whether the resident cut refines it, its stamp, then the list of the visited ones.
    bucket: u32     // Where it draws: the bucket of its primitive and mirroring for the first chunk of the pool,
    slot:   u32     // and the instance slot of these draws.
    demand: u32     // Demand of the clusters of its mesh, `CutNone` when it asks for none.
}

impl CutView
{
    const Shadow   = 1_u32      // Its distances are the clip w, along `depth` rather than from `eye`.
    const Resident = 2_u32      // It draws the resident cut.
    const Draw     = 4_u32      // It draws into the buckets rather than into the list,
    const Measure  = 8_u32      // or only counts its wanted indices.
    const Cone     = 16_u32     // It leaves out the clusters that face away: its passes cull back faces.
    const Adaptive = 64_u32     // Limit refinement by projected triangle density.
    const Aggregate = 128_u32   // The measured footprint can also guide the cuts of shadow pages.
    const ClipRoundoff = 32.0_f32 / 16777216.0_f32    // Allows for both evaluations of a clip plane, including placement, projection and normalization.
}

// A seeded shadow view.
//
// Nothing of it outlives its frame. A page of a virtual shadow map, whose index among the views changes from frame to frame, is
// described by this record alone.
struct CutShadow
{
    toClip:       [16] f32     // Rows of the transform from world to clip.
    depth:        [4] f32      // Clip w of a point of the world.
    pixels:       f32          // Texels that one unit covers where this w is one,
    error:        f32          // and those that the error of a caster can cover.
    bucket:       u32          // First bucket of its clusters,
    classic:      u32          // and of its classic levels.
    runs:         u32          // Counts of the room that each seeded primitive reserved, in the cut buffer.
    classicError: f32          // Texels that the error of a classic level can cover.
    levelBit:     u32          // Bit of the level of a virtual shadow map, zero for another view.
    unused:       u32
}

// How the instances of a primitive seed the cut.
struct CutPrimitive
{
    mesh:       u32     = CutNone                // Its hierarchy, `CutNone` when it is not seeded.
    buckets:    [2] u32                          // Its first bucket, unmirrored then mirrored, `CutNone` when it does not draw: its views then only measure.
    flags:      u32                              // Of its views: [[CutView.Cone]].
    demand:     u32                              // Demand of its mesh.
    visibility: u32                              // Place of its visibility in that of an instance slot.
    shadow:     u32     = CutNone                // Its first bucket in those of a shadow view, `CutNone` when it casts no seeded shadow.
    gates:      [2] u32 = [CutNone, CutNone]     // Gate of its casters, then of its views of the camera, `CutNone` when they always draw clusters.
    classic:    [2] u32 = [CutNone, CutNone]     // With a gate of the camera, bucket of its first classic level, unmirrored then mirrored.
    classicSlot: u32                            // Offset of the primitive in its mesh, independent of the gates of this frame.
}

// What chooses between the clusters and a classic level of a primitive. Its classic levels follow.
struct CutGate
{
    levels:   u32
    resident: u32         // Finest level that is on the GPU.
    classic:  u32         // First classic bucket of a shadow view, or number of extra camera ranges.
    feedback: u32         // Its feedback, in the cut buffer.
    room:     u32         // Draws that each of its buckets of clusters holds in a view.
    ordinal:  u32         // Its place among the seeded primitives of a view, or among the gated primitives of the camera.
    center:   [3] f32     // Its local box.
    extent:   [3] f32
}

// A classic level of a gate.
struct CutLevel
{
    error:   f32
    measure: u32     // Indices that the gate compares with those of the clusters.
    indices: u32     // Indices that its draw takes,
    first:   u32     // from this one.
}

// What a frame reports about a gated primitive.
struct CutFeedback
{
    classic:       u32     // Instances that drew a classic level,
    overflow:      u32     // those that found no room for their clusters,
    run:           u32     // the most clusters that its buckets were asked for,
    texels:        u32     // the largest texels that its classic casters measured, as the bits of a float,
    level:         u32     // and its levels less the finest one that they drew, zero for none.
    lacksClusters: u32     // Levels of the virtual shadow maps that miss clusters,
    lacksLevels:   u32     // those that miss a classic level,
    lacksRoom:     u32     // and those where an instance overflowed.
}

// The indirect draws of a bucket, as words of the cut buffer.
struct CutBucket
{
    count:    u32
    commands: u32
    slots:    u32     // The instance slot of each draw, then how far it moves its caster away from the light.
    capacity: u32
}

impl CutBucket
{
    // Tells whether the bucket has one command for all its draws, whose instances are the count of the bucket.
    mtd const isInstanced()->bool => .count == .commands + 1
}

// An instance that the culling gives to the cut.
struct CutSeed
{
    slot:      u32
    primitive: u32     // Times two, plus one when the instance mirrors it.
    view:      u32     // Zero for the camera, one more than its index for a shadow view.
}

// The start of the work of the cut, in the cut buffer. The seeds follow.
struct CutWork
{
    seeds:        u32
    setup:        [3] u32     // Dispatch that resolves the views.
    pool:         u32         // Words of values that the seeded views took.
    queued:       u32         // Entries of the queue,
    waveBegin:    u32         // of which those of the current wave.
    waveEnd:      u32
    wave:         [3] u32     // Dispatch of the wave,
    whole:        [3] u32     // of a pass over the queue,
    residency:    [3] u32     // of a residency pass,
    removed:      u32         // whether it removed a group,
    unused:       [2] u32
    converge:     [3] u32     // and of the passes with a workgroup for each view.
    views:        u32         // Views resolved.
    gatedSeeds:   u32         // Seeds that the gated views asked for, with room or not,
    gatedPool:    u32         // and words of values.
    phaseBegin:   u32         // First entry that the second phase of occlusion queued, zero in the first one,
    decided:      u32         // Gated camera views with hidden groups.
    end:          u32
    lateTests:    [3] u32     // Dispatch over the cluster tests listed by the first phase.
}

// Returns the four floats that start at a word of a buffer.
func vectorAt(words: [*] const u32, at: u32)->F32x4
{
    return cast #bit (F32x4, cast(U32x4, [words[at], words[at + 1], words[at + 2], words[at + 3]]))
}

// The depth of what a frame drew first, reduced to the farthest one over each square of pixels.
struct DepthPyramid
{
    texture: u32
    levels:  s32
    view:    S32x2     // Pixels of the depth that it reduces,
    size:    S32x2     // and texels of its first level.
}

// What the corners of a box cover on the screen.
struct ProjectedBox
{
    low, high: F32x2     // In normalized device coordinates.
    nearest:   f32       // Stored depth of the nearest corner.
    isCrossed: bool      // A corner is before the near plane or behind the eye.
}

impl ProjectedBox
{
    // Takes one more corner, by its place in clip space, and tells whether it is in front of the near plane.
    mtd add(clip: F32x4)->bool
    {
        if clip.w <= 0 or clip.z <= -clip.w
        {
            .isCrossed = true
            return false
        }

        let place = clip.xyz / clip.w
        .low     = Swag.min(.low, place.xy)
        .high    = Swag.max(.high, place.xy)
        .nearest = Swag.min(.nearest, place.z * 0.5 + 0.5)
        return true
    }
}

impl DepthPyramid
{
    // How far behind the pyramid a box must be to be hidden, for the rounding of its projection against the depth of the raster.
    private const Margin = 1e-6_f32

    // Tells whether a box is wholly behind the depth that was drawn.
    //
    // Its nearest corner must be farther than the farthest depth over the pixels that it can cover, and one more on each side.
    mtd const hides(box: *const ProjectedBox)->bool
    {
        if box.isCrossed
        {
            return false
        }

        // The first row is the one of clip y -1.
        let size  = cast(F32x2, .view)
        let last  = .view - 1
        let first = Swag.min(Swag.max(cast(S32x2, Swag.floor((box.low * 0.5 + 0.5) * size)) - 1, 0), last)
        let end   = Swag.min(Swag.max(cast(S32x2, Swag.floor((box.high * 0.5 + 0.5) * size)) + 1, 0), last)

        // Take the finest level where the pixels are in at most four texels along each axis: fewer texels
        // would reach far past a small box, where a gap of a rough surface shows a farther depth. Texel `c` of level `l` starts at
        // `c * 2^(l + 1)`. The last texel of a compact level can cover extra edge pixels, which clamp to that texel here.
        var level = 0_s32
        while level + 1 < .levels and Swag.vecAny((end >> (level + 1)) - (first >> (level + 1)) > 3)
        {
            level += 1
        }

        let texels   = Swag.max(.size >> level, 1) - 1
        let from     = Swag.min(first >> (level + 1), texels)
        let final    = Swag.min(end >> (level + 1), texels)
        var farthest = 0.0_f32
        for y in from.y to final.y
        {
            for x in from.x to final.x
            {
                farthest = Swag.max(farthest, fetchTexel(.texture, [x, y], level).y)
            }
        }

        return box.nearest > farthest + Margin
    }
}
