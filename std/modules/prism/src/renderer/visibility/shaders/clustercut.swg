#global internal
#global namespace Shading

// Cuts the hierarchies of clusters of the instances of a frame, with the rule of [[Prism.MeshClusterDag.cut]] and
// [[Prism.MeshClusterDag.drawn]].
//
// The first views are those that the CPU wrote. The culling of the instances appends a seed for each instance of a hierarchy that it
// keeps, in the camera or in a shadow view, and the cut builds the view of this seed as the CPU would.
//
// A group asks to be refined when the error of what it produced covers more pixels than the view allows, at the point of its children
// nearest to the view. The root always is. What a group asks raises every group that its products are children of, so the refined
// groups are closed toward the root. The values are those of the CPU, the largest of the group's own and of the groups below, as the
// bits of floats: positive floats order as their bits do. A cluster is drawn when its parent group is refined, the group that
// produced it is not, and its box meets the frustum.
//
// The cut traverses each hierarchy from the root. A group has a reach, a box that holds its children and every group below it, and its
// error is at least that of every group below. A group whose reach is out of view, or whose error is small enough there, is measured,
// and the groups that produced its children are not visited: the work follows the groups that the cut refines and their boundary, not
// the size of the hierarchy. The test of the reach is wider, for the rounding, so that it never skips a group that asks. A group is
// visited when its stamp has the stamp of the frame.
//
// Every step works on one queue of groups shared by all the views ([[ClusterCutStep]]), so that a view of many groups is spread over as
// many workgroups as many small views.
//
// With residency, a group of the wanted cut stays refined while every group that its products belong to does, and each child of it in
// view is on the GPU or is replaced by its refined producer, as in [[Prism.MeshClusterDag.keepResident]]. Passes over the queue remove
// the groups that fail. The set that they leave is the largest one that holds, whatever the order of the removals.
//
// With occlusion, the first phase draws the clusters that were visible in the frame before, and lists every cluster in view for the
// second one, which tests each of them against the pyramid of the depth that the first one drew. A visible cluster that the first
// phase did not draw goes to its bucket and to the second list of the bucket, for a second prepass. A hidden cluster is behind what is
// drawn, so no pixel changes.
//
// The traversal of a seeded view of the camera also tests the reach of its groups against the pyramid. Only a group that asks itself to
// be refined can be left hidden: it stays refined, so the cut out of its reach does not change, and it draws nothing. The first phase
// leaves hidden the groups that the second one of the frame before hid. The second phase tests them again, and descends those that show
// in a part of the queue of its own.
//
// A gated view chooses between its clusters and a classic level, which it draws when its wanted cut has more than two thirds of the
// indices of this level, or when it finds no room. Its emit first counts, then the gate decides, and a second emit lists. It hides
// groups only when its mesh bounds the indices below each group. The views that these bounds do not settle descend their hidden groups.
struct ClusterCutPush
{
    tables:          ConstElements!{u32}     // Descriptors of the hierarchies ([[ClusterMesh]]),
    residency:       ConstElements!{u32}     // of the place and of the residency of their clusters,
    views:           u32                     // of the views of the frame ([[ClusterView]]),
    outputs:         Elements!{u32}          // and of the cut buffer ([[CutHeader]]).
    viewCount:       u32                     // Views that the CPU wrote, before the seeded ones.
    listBase:        u32                     // Word of the cut buffer of the list of the drawn clusters,
    listCapacity:    u32                     // and pairs of a view and a cluster that it holds.
    bucketTable:     u32                     // Word of the views of the buckets.
    resetWords:      u32                     // Words that the reset clears.
    meshRecords:     u32                     // Word of the cut buffer of the arguments of the mesh tasks of each bucket.
    occlusion:       u32                     // `HidesClusters` when the draws have two phases, with `HidesGroups` when the traversal also hides groups.
    visibility:      Elements!{u32}          // Descriptor of the visibility of the views.
    visibilityTable: u32                     // Word of the views of the first word of the visibility of each view that the CPU wrote.
    stamp:           u32                     // Of the visibility of the frame. The frame before has one less.
    testBase:        u32                     // Word of the cut buffer of the list of the clusters for the second phase,
    testCapacity:    u32                     // and clusters that it holds.
    bucketCount:     u32                     // Buckets of the first lists. The second lists follow.
    pyramid:         u32                     // Depth pyramid, for the second phase,
    sampler:         u32                     // and its sampler.
    levels:          u32
    viewSize:        U32x2     // Pixels of the depth that the pyramid reduces,
    pyramidSize:     U32x2     // and texels of its first level.
    cutStamp:        u32       // Of the groups that the traversal visits, never zero.
    frameTable:      u32       // Word of the views of the frame ([[CutFrame]]).
    drawTable:       u32       // Descriptor of the draw records.
    seedBase:        u32       // Word of the cut buffer of its work ([[CutWork]]).
    seedTable:       u32       // Word of the views of the seeding of each primitive ([[CutPrimitive]]).
    seedCapacity:    u32       // Seeds that the work holds.
    step:            u32       // The [[ClusterCutStep]] of the dispatch, with `SecondPhase` or `Descent`, and its argument from bit 8.
}

// The steps of the cut. An invocation has one view, or one entry of the queue.
enum ClusterCutStep: u32
{
    Setup           // Resolves a view and queues its root.
    WaveArgs        // Sets the dispatch of the next wave: the entries that the wave before queued.
    Expand          // Visits the groups that produced the children of an entry of the wave.
    QueueArgs       // Sets the dispatch over the queue.
    Raise           // Raises the groups above by what a group of a level asks. The argument is the level.
    Resident        // Starts the resident cut as the wanted one.
    PassArgs        // Sets the dispatch of the next residency pass. The argument is one for the first pass.
    Remove          // Removes from the resident cut a group that fails.
    Converge        // Repeats the residency passes of a view, one workgroup for each, until none removes a group.
    ViewArgs        // Sets the dispatch of the last ones, when the residency passes still removed a group.
    Emit            // Lists the clusters of a refined group.
    Clear           // Clears the visibility that the first phase read, for the second one.
    Gate            // Decides between the clusters and the classic level of a gated view. The argument is one after the descent.
    GatedEmit       // Lists the clusters of a refined group of a gated view that keeps them.
    Phase           // Starts the part of the queue of the second phase.
    Test            // Tests the reach of a group that the first phase could leave hidden, and queues it again when it shows.
    PhaseArgs       // Sets the dispatch over the part of the queue of the second phase.
    Descend         // Starts the part of the queue of the descent of the undecided views.
    Requeue         // Queues again a hidden group of these views.
    DescendArgs     // Sets the dispatch over the part of the queue of the descent.
}

impl ClusterCutPush
{
    // Marks a step of the second phase of occlusion, which works on its part of the queue,
    const SecondPhase = 0x80_u32

    // and a step of the descent of the undecided views, which works on its own.
    const Descent = 0x40_u32

    const HidesClusters = 1_u32
    const HidesGroups   = 2_u32
}

// The counts at the start of the cut buffer. The indices of the wanted cut of each view follow.
struct CutHeader
{
    drawn:         u32     // Clusters listed as drawn,
    tested:        u32     // and for the second phase.
    visited:       u32     // Groups that the traversals visited.
    faced:         u32     // Clusters that the normal cones left out.
    widest:        u32     // The most workgroups of a step.
    converged:     u32     // Frames whose residency needed a workgroup for each view.
    casterPool:    u32     // Words of values that the seeded casters asked for, with room or not,
    gatedSeeds:    u32     // seeds of the gated views,
    gatedPool:     u32     // and words of values of those of the camera.
    unseeded:      u32     // Instances that found no seed.
    hiddenGroups:  u32     // Groups left hidden at the end of the frame,
    revivedGroups: u32     // and those that the second phase descended again.
}

// The header of a hierarchy, as words of the tables.
struct ClusterMesh
{
    groups:       u32     // Its [[ClusterGroup]],
    groupCount:   u32
    parents:      u32     // the runs of their parents,
    clusters:     u32     // and its [[Cluster]].
    clusterCount: u32
    levels:       u32
    residency:    u32     // In the residency table: a word for each group,
    placements:   u32     // then the [[ClusterPlace]] of each cluster, then whether it is there.
    bounds:       u32     // Bounds of the indices below each group, `CutNone` when it has none.
}

struct ClusterGroup
{
    low:         [3] f32     // Box of its children.
    high:        [3] f32
    error:       f32     // Of what it produced.
    firstParent: u32     // Groups that its products are children of.
    parentCount: u32
    level:       u32
    firstChild:  u32
    childCount:  u32
    reachLow:    [3] f32     // Box of its children and of every group below it.
    reachHigh:   [3] f32
}

struct Cluster
{
    low:     [3] f32
    high:    [3] f32
    source:  u32     // Group that produced it, `CutNone` for the original triangles.
    group:   u32
    indices: u32
    unused:  [3] u32
    cone:    [4] f32     // Axis of its normals, then the sine of their spread.
}

// Where the page of a cluster is in the pool.
struct ClusterPlace
{
    corner: u32
    chunk:  u32     // `CutNone` out of the pool.
}

// The bounds of the indices that the cut draws below a group.
struct ClusterBounds
{
    points: u32          // Breakpoints that it keeps.
    leaves: u32          // Indices below them all.
    steps:  [30] u32     // For each one, its error, then the indices from it on.
}

// A view of a hierarchy as the setup resolves it, in the cut buffer.
struct ResolvedView
{
    using view: CutView

    visited:    u32     // Groups visited.
    visibility: u32     // First word of its visibility.
    isValid:    u32
    gate:       u32         // Its [[CutGate]] in the views, `CutNone` for a view that is not gated.
    limit:      u32         // Two thirds of the indices of its classic level.
    wanted:     u32         // Indices of its wanted cut,
    drawn:      u32         // and clusters of its resident one.
    shadow:     u32         // Its [[CutShadow]] in the views.
    level:      u32         // Classic level that it draws in place of its clusters,
    texels:     f32         // and texels of its measure.
    choice:     u32         // `ChoseClusters`, `ChoseClassic` or `ChosePrefetch`, zero before.
    missing:    u32         // Whether a coarser cluster stands for missing ones.
    high:       u32         // Sum of the most indices below its hidden groups,
    low:        u32         // the largest of the fewest ones,
    hidden:     u32         // and number of these groups, with `Unbounded` when one has no bound.
    descends:   u32         // Whether it descends them.
    cone:       [4] f32     // Eye in the space of the primitive then one, or direction of the view then zero.
}

const ClusterMeshWords  = cast(u32, #sizeof(ClusterMesh) / 4)
const ClusterGroupWords = cast(u32, #sizeof(ClusterGroup) / 4)
const ClusterWords      = cast(u32, #sizeof(Cluster) / 4)
const ClusterBoundWords = cast(u32, #sizeof(ClusterBounds) / 4)
const CutHeaderWords    = cast(u32, #sizeof(CutHeader) / 4)
const CutWorkWords      = cast(u32, #sizeof(CutWork) / 4)
const ResolvedWords     = cast(u32, #sizeof(ResolvedView) / 4)

// Words of the visibility of a view before its bits: instance slot, mesh and stamp. A bit for each cluster and one for each group
// follow.
const ClusterVisibilityHeader = 3_u32

// Flag of a view, after those of [[CutView]]: it found no room for its values, so it draws its classic level.
private const IsClassic = 32_u32

private const ChoseClusters = 1_u32
private const ChoseClassic  = 2_u32
private const ChosePrefetch = 3_u32     // The classic level, while the missing pages are streamed.
private const Unbounded     = 0x80000000_u32

// Marks of a queued group.
private const Expands   = 0x80000000_u32     // The view may need its reach, so the groups that produced its children are visited.
private const IsHidden  = 0x40000000_u32     // Its reach is hidden, so they are not.
private const IsTested  = 0x20000000_u32     // Its reach is tested against the pyramid.
private const IsRevived = 0x10000000_u32     // It was hidden, and it is queued again to be descended.
private const GroupMask = 0x0FFFFFFF_u32

// Marks a cluster that the first phase drew.
private const IsDrawn = 0x80000000_u32

const RootPriority = 1e30_f32

// The share by which the test of a reach is wider, for the rounding of the boxes and distances of the groups below.
private const ReachMargin = 1e-3_f32

// Workgroups in a row of a dispatch: the fewest that Vulkan allows.
private const CutRow   = 65535_u32
private const CutGroup = 64_u32

private groupshared var RemovedGroups: u32

private func workgroupIndex()->u32
{
    let group = Swag.Shader.workgroupId()
    return group.y * Swag.Shader.workgroupCount().x + group.x
}

private func invocationIndex()->u32 => workgroupIndex() * CutGroup + Swag.Shader.localInvocationId().x

// Returns the arguments of a dispatch of some workgroups.
private func rowsOf(groups: u32)->[3] u32 => [Swag.min(groups, CutRow), Swag.max((groups + CutRow - 1) / CutRow, 1), 1]

private func vectorOf(v: [3] f32)->F32x3 => [v[0], v[1], v[2]]

private func storeVector(words: [*] u32, at: u32, v: F32x4)
{
    let bits = cast #bit (U32x4, v)
    words[at]     = bits.x
    words[at + 1] = bits.y
    words[at + 2] = bits.z
    words[at + 3] = bits.w
}

// Returns the first index, in its chunk, of the page at a corner: the corner has 10 bits below the page, which has a head of 16 words
// ([[Prism.ClusterPagePlace.firstIndex]]).
private func pageFirstIndex(corner: u32)->u32 => ((corner >> 10) + 16) * 2

// A box by its corners.
private struct CornerBox
{
    low, high: F32x3
}

impl CornerBox
{
    mtd const corner(index: u32)->F32x3
    {
        return [index & 1 != 0 ? .high.x : .low.x, index & 2 != 0 ? .high.y : .low.y, index & 4 != 0 ? .high.z : .low.z]
    }
}

// A resolved view, as the steps use it.
private struct ClusterView
{
    planes:     [6] F32x4
    model:      Columns4x4
    depth:      F32x4
    windReach:  f32
    eye:        F32x3
    pixels:     f32
    scale:      f32
    error:      f32
    mesh:       u32
    flags:      u32
    values:     u32
    bucket:     u32
    slot:       u32
    demand:     u32
    visibility: u32
    gate:       u32
    shadow:     u32
    choice:     u32
    descends:   bool
    hides:      bool     // Whether the traversal tests the reach of its groups against the pyramid.
    index:      u32
    tables:     ClusterMesh
}

private impl ClusterView
{
    mtd const has(flag: u32)->bool => .flags & flag != 0

    // The words of its areas.
    mtd const residentOf(group: u32)->u32 => .values + .tables.groupCount + group
    mtd const stampOf(group: u32)->u32    => .values + .tables.groupCount * 2 + group
    mtd const listOf(place: u32)->u32     => .values + .tables.groupCount * 3 + place

    // The word of the visibility of a cluster, and of a group.
    mtd const bitsOf(cluster: u32)->u32    => .visibility + ClusterVisibilityHeader + cluster / 32
    mtd const groupBitsOf(group: u32)->u32 => .bitsOf(.tables.clusterCount + 31) + group / 32

    // Tells whether a box is not out of a plane of the view.
    #[Swag.StrictFloat]
    mtd const sees(box: CornerBox)->bool
    {
        if Swag.vecAny(box.low > box.high)
        {
            return false
        }

        let center = box.low * 0.5 + box.high * 0.5
        let extent = Swag.max(center - box.low, box.high - center) + .windReach
        for i in 6_u32
        {
            let plane  = .planes[i]
            let reach  = Swag.abs(plane.x) * extent.x + Swag.abs(plane.y) * extent.y + Swag.abs(plane.z) * extent.z
            let offset = plane.x * center.x + plane.y * center.y + plane.z * center.z - plane.w
            if not (offset + reach >= 0)
            {
                return false
            }
        }

        return true
    }

    // Returns the place of a point in the world, as [[Prism.Matrix4x4.transformPoint]].
    #[Swag.StrictFloat]
    mtd const place(p: F32x3)->F32x3
    {
        let world = .model[0] * p.x + .model[1] * p.y + .model[2] * p.z + .model[3]
        return world.xyz / world.w
    }

    mtd const placeCorners(box: CornerBox)->CornerBox
    {
        let first  = .place(box.low)
        var placed = CornerBox{first, first}
        for corner in 1_u32 until 8
        {
            let point = .place(box.corner(corner))
            placed.low  = Swag.min(placed.low, point)
            placed.high = Swag.max(placed.high, point)
        }

        return placed
    }

    // Returns the distance of the nearest point of a box, as [[Prism.MeshClusterView.nearest]].
    #[Swag.StrictFloat]
    mtd const nearestTo(box: CornerBox)->f32
    {
        let placed = .placeCorners({box.low - .windReach, box.high + .windReach})
        if .has(CutView.Shadow)
        {
            let nearest = Swag.min(.depth.xyz * placed.low, .depth.xyz * placed.high)
            return nearest.x + nearest.y + nearest.z + .depth.w
        }

        return lodDistance((placed.low + placed.high) * 0.5 - .eye, (placed.high - placed.low) * 0.5, .depth)
    }

    // Returns the pixels that the error of what a group produced covers, zero out of view, as
    // [[Prism.MeshClusterDag.projectedError]].
    #[Swag.StrictFloat]
    mtd const projectError(group: *const ClusterGroup)->f32
    {
        let box = CornerBox{vectorOf(group.low), vectorOf(group.high)}
        if not .sees(box)
        {
            return 0
        }

        return .error == 0 ? 1.0_f32 : group.error * .pixels * .scale / Swag.max(.nearestTo(box), 0.0001)
    }

    // Tells whether a group, or a group below it, can ask to be refined.
    //
    // Its wider reach must be in view, and its error, at least that of every group below, must cover more than the view allows at the
    // nearest point of that reach.
    mtd const reaches(group: *const ClusterGroup)->bool
    {
        let reach = widenReach(group)
        if not .sees(reach)
        {
            return false
        }

        if .error == 0
        {
            return true
        }

        let nearest = .nearestTo(reach) * (1 - ReachMargin)
        return group.error * .pixels * .scale / Swag.max(nearest, 0.0001) * (1 + ReachMargin) > .error
    }

    // Tells whether every triangle of a cluster faces away from the camera, by its normal cone, from anywhere in the sphere around its
    // box.
    mtd const isBehind(cluster: *const Cluster, cone: F32x4)->bool
    {
        let normals: F32x4 = [cluster.cone[0], cluster.cone[1], cluster.cone[2], cluster.cone[3]]
        if Swag.vecDot(normals.xyz, normals.xyz) < 0.5
        {
            return false
        }

        var direction = cone.xyz
        var radius    = 0.0_f32
        if cone.w != 0
        {
            let low  = vectorOf(cluster.low)
            let high = vectorOf(cluster.high)
            direction = (low + high) * 0.5 - cone.xyz
            radius    = Swag.vecLength((high - low) * 0.5)
        }

        // A margin for the rounding of the transforms.
        let distance = Swag.vecLength(direction)
        return Swag.vecDot(direction, normals.xyz) >= normals.w * distance + radius + 1e-4 * distance
    }
}

// Returns the reach of a group, wider for the rounding of the boxes and distances of the groups below.
private func widenReach(group: *const ClusterGroup)->CornerBox
{
    let low    = vectorOf(group.reachLow)
    let high   = vectorOf(group.reachHigh)
    let margin = (high - low) * ReachMargin + Swag.max(Swag.abs(low), Swag.abs(high)) * ReachMargin + 1e-6
    return {low - margin, high + margin}
}

// Returns a plane with a unit normal, then its distance, as [[Prism.Frustum3.fromMatrix]].
#[Swag.StrictFloat]
private func unitPlane(plane: F32x4)->F32x4
{
    let size   = Swag.max(Swag.max(Swag.abs(plane.x), Swag.abs(plane.y)), Swag.abs(plane.z))
    if size == 0
    {
        return [0, 0, 0, -plane.w]
    }

    let v      = plane.xyz / size
    let length = size * Swag.sqrt(v.x * v.x + v.y * v.y + v.z * v.z)
    return [plane.x / length, plane.y / length, plane.z / length, -plane.w / length]
}

private impl ClusterCutPush
{
    mtd const isSecond()->bool => .step & SecondPhase != 0

    mtd const header()->*CutHeader                                               => recordTo!{CutHeader}(.outputs.items(), 0)
    mtd const work()->*CutWork                                                   => recordTo!{CutWork}(.outputs.items(), .seedBase)
    mtd const frame()->*const CutFrame                                           => recordAt!{CutFrame}(bufferAt!{u32}(.views), .frameTable)
    mtd const gateOf(view: *const ClusterView)->*const CutGate                   => recordAt!{CutGate}(bufferAt!{u32}(.views), view.gate)
    mtd const groupOf(view: *const ClusterView, group: u32)->*const ClusterGroup => recordAt!{ClusterGroup}(.tables.items(), view.tables.groups + group * ClusterGroupWords)
    mtd const clusterOf(view: *const ClusterView, cluster: u32)->*const Cluster  => recordAt!{Cluster}(.tables.items(), view.tables.clusters + cluster * ClusterWords)
    mtd const resolvedWord(view: u32)->u32                                       => .frame().resolved + view * ResolvedWords
    mtd const resolvedOf(view: u32)->*ResolvedView                               => recordTo!{ResolvedView}(.outputs.items(), .resolvedWord(view))

    // Returns the views to resolve: those of the CPU, then a view for each seed.
    mtd const countViews()->u32 => .viewCount + Swag.min(.work().seeds, .seedCapacity)

    // Returns a seed: its slot, its primitive with whether the instance mirrors it, and its view.
    mtd const seedOf(seed: u32)->CutSeed => deref recordTo!{CutSeed}(.outputs.items(), .seedBase + CutWorkWords + seed * 3)

    mtd const primitiveOf(seed: CutSeed)->*const CutPrimitive
    {
        return recordAt!{CutPrimitive}(bufferAt!{u32}(.views), .seedTable + (seed.primitive >> 1) * cast(u32, #sizeof(CutPrimitive) / 4))
    }

    mtd const levelOf(gate, level: u32)->*const CutLevel
    {
        return recordAt!{CutLevel}(bufferAt!{u32}(.views), gate + cast(u32, #sizeof(CutGate) / 4) + level * cast(u32, #sizeof(CutLevel) / 4))
    }

    mtd const windReach(slot: u32)->f32
    {
        if .drawTable == 0
        {
            return 0
        }

        let location = drawRecordLocation(.drawTable, slot)
        let response = bufferAt!{F32x4}(location.x)[location.y * DrawRecordVectors + 8]
        return windReachOf(response)
    }

    // Tells whether a box placed by a transform is wholly behind the depth that the first phase drew.
    mtd const isBoxHidden(box: CornerBox, model: Columns4x4, padding: f32)->bool
    {
        let words     = bufferAt!{u32}(.views)
        let x         = vectorAt(words, .frameTable + 8)
        let y         = vectorAt(words, .frameTable + 12)
        let z         = vectorAt(words, .frameTable + 16)
        let t         = vectorAt(words, .frameTable + 20)
        var projected = ProjectedBox{low: [1, 1], high: [-1, -1], nearest: 1}
        for corner in 8_u32
        {
            let p     = CornerBox{box.low - padding, box.high + padding}.corner(corner)
            let world = p.x * model[0].xyz + p.y * model[1].xyz + p.z * model[2].xyz + model[3].xyz
            if not projected.add(world.x * x + world.y * y + world.z * z + t)
            {
                return false
            }
        }

        let pyramid = DepthPyramid{.pyramid, cast(s32, .levels), cast(S32x2, .viewSize), cast(S32x2, .pyramidSize)}
        return pyramid.hides(ref projected)
    }

    // Appends a draw to a bucket, and returns its place, `CutNone` when the bucket is full.
    //
    // A draw reads its instance slot at its first instance: its place, or `named` when it has one. A draw of a second list names the place
    // of the same cluster in the first list. `offset` is how far its caster moves away from the light.
    mtd const appendDraw(bucketIndex, indices, first, vertex, slot: u32, named = CutNone, offset = 0.0_f32, writeOffset = true)->u32
    {
        let outputs = .outputs.items()
        let bucket  = recordAt!{CutBucket}(bufferAt!{u32}(.views), .bucketTable + bucketIndex * 4)
        let draw    = Swag.Shader.atomicAdd(ref outputs[bucket.count], 1)
        if draw >= bucket.capacity
        {
            // The count of an instanced bucket is what its command draws.
            if bucket.isInstanced()
            {
                discard Swag.Shader.atomicAdd(ref outputs[bucket.count], 0xFFFFFFFF)
            }

            return CutNone
        }

        if bucket.isInstanced()
        {
            outputs[bucket.commands]     = indices
            outputs[bucket.commands + 2] = first
        }
        else
        {
            deref recordTo!{ClusterDraw}(outputs, bucket.commands + draw * 5) = {indices, 1, first, vertex, named == CutNone ? draw : named}
        }

        outputs[bucket.slots + draw] = slot
        if writeOffset
        {
            outputs[bucket.slots + bucket.capacity + draw] = cast #bit (u32, offset)
        }

        // The first draw of each run of 32 adds a workgroup of the task stage.
        if draw % 32 == 0
        {
            let record = .meshRecords + bucketIndex * 3
            discard Swag.Shader.atomicMax(ref outputs[record], draw / 32 + 1)
            outputs[record + 1] = 1
            outputs[record + 2] = 1
        }

        return draw
    }

    // Appends a cluster that the second phase draws to its bucket, and to the second list of the bucket.
    mtd const appendSecond(bucket, indices, corner, slot: u32)
    {
        let draw = .appendDraw(bucket, indices, pageFirstIndex(corner), corner, slot)
        if draw != CutNone
        {
            discard .appendDraw(bucket + .bucketCount, indices, pageFirstIndex(corner), corner, slot, draw)
        }
    }
}

// The arguments of an indexed indirect draw.
private struct ClusterDraw
{
    indices:   u32
    instances: u32
    first:     u32
    vertex:    u32
    instance:  u32
}

// Clears the counts of the cut buffer, and opens its work: the first dispatch has the views that the CPU wrote until the seeds raise it.
#[Swag.Shader.Compute(64)]
func resetCut(push: ClusterCutPush)
{
    let word    = invocationIndex()
    let outputs = push.outputs.items()
    let field   = word - #wrap push.seedBase
    if field < CutWorkWords
    {
        let setup   = rowsOf((push.viewCount + CutGroup - 1) / CutGroup)
        let isSetup = field >= 1 and field <= 3
        outputs[word] = not isSetup ? 0 : field == 1 ? setup[0] : field == 2 ? setup[1] : setup[2]
    }
    else if word < push.resetWords
    {
        outputs[word] = 0
    }
}

// Tests a cluster that the cut listed against the depth of the first phase.
#[Swag.Shader.Compute(64)]
func testClusters(push: ClusterCutPush)
{
    let entry = invocationIndex()
    if entry >= Swag.min(push.header().tested, push.testCapacity)
    {
        return
    }

    let outputs = push.outputs.items()
    let tables  = push.tables.items()
    let packed  = outputs[push.testBase + entry * 2]
    let number  = outputs[push.testBase + entry * 2 + 1]
    let word    = push.resolvedWord(packed & ~IsDrawn)
    let view    = recordTo!{ResolvedView}(outputs, word)
    let mesh    = recordAt!{ClusterMesh}(tables, view.mesh * ClusterMeshWords)
    let cluster = recordAt!{Cluster}(tables, mesh.clusters + number * ClusterWords)
    var model: Columns4x4
    for i in 4_u32
    {
        model[i] = vectorAt(outputs, word + 24 + i * 4)
    }

    if push.isBoxHidden({vectorOf(cluster.low), vectorOf(cluster.high)}, model, push.windReach(view.slot))
    {
        return
    }

    let bits = view.visibility + ClusterVisibilityHeader + number / 32
    discard Swag.Shader.atomicOr(ref push.visibility[bits], 1_u32 << (number % 32))
    if packed & IsDrawn == 0
    {
        let place = recordAt!{ClusterPlace}(push.residency.items(), mesh.placements + number * 2)
        push.appendSecond(view.bucket + place.chunk, cluster.indices, place.corner, view.slot)
    }
}

private impl ClusterCutPush
{
    // Resolves a view that the CPU wrote.
    mtd const readView(index: u32, view: *ClusterView)
    {
        let words = bufferAt!{u32}(.views)
        .loadShared(words, index * cast(u32, #offsetof(ResolvedView.visited) / 4), view)
        view.visibility = .occlusion != 0 ? words[.visibilityTable + index] : 0
        view.gate       = CutNone
    }

    // Loads what the record of a view of the CPU and that of a resolved view share.
    mtd const loadShared(words: [*] const u32, word: u32, view: *ClusterView)
    {
        let record = recordAt!{ResolvedView}(words, word)
        for i in 6_u32
        {
            view.planes[i] = vectorAt(words, word + i * 4)
        }

        for i in 4_u32
        {
            view.model[i] = vectorAt(words, word + 24 + i * 4)
        }

        view.depth     = vectorAt(words, word + 40)
        view.eye       = vectorOf(record.eye)
        view.pixels    = record.pixels
        view.scale     = record.scale
        view.error     = record.error
        view.mesh      = record.mesh
        view.flags     = record.flags
        view.values    = record.values
        view.bucket    = record.bucket
        view.slot      = record.slot
        view.windReach = .windReach(view.slot)
        view.demand    = record.demand
    }

    // Takes the hierarchy of a view, and decides whether its traversal tests the reach of its groups against the pyramid.
    //
    // Only a seeded view of the camera that draws does. A gate weighs the indices of the whole wanted cut, so a gated view does only when
    // its hierarchy bounds the indices below each group.
    mtd const openMesh(view: *ClusterView)
    {
        view.tables = deref recordAt!{ClusterMesh}(.tables.items(), view.mesh * ClusterMeshWords)
        view.hides  = .occlusion & HidesGroups != 0 and
                      view.visibility != CutNone and view.index >= .viewCount and
                      view.flags & (CutView.Draw | CutView.Shadow) == CutView.Draw and
                      (view.gate == CutNone or view.tables.bounds != CutNone)
    }

    // Loads a view that the setup resolved as valid, with its hierarchy.
    mtd const loadView(index: u32, view: *ClusterView)
    {
        let word   = .resolvedWord(index)
        let record = recordTo!{ResolvedView}(.outputs.items(), word)
        .loadShared(.outputs.items(), word, view)
        view.index      = index
        view.visibility = record.visibility
        view.gate       = record.gate
        view.shadow     = record.shadow
        view.choice     = record.choice
        view.descends   = record.descends != 0
        .openMesh(view)
    }

    // Takes the words of the values of a seeded view, and tells whether it has room. The counts have what the views ask for, room or not.
    mtd const takeValues(seed: CutSeed, seeding: *const CutPrimitive, view: *ClusterView)->bool
    {
        let frame = .frame()
        let words = .tables[seeding.mesh * ClusterMeshWords + 1] * 4
        view.values = 0
        if seed.view != 0
        {
            let taken   = Swag.Shader.atomicAdd(ref .header().casterPool, words)
            let hasRoom = taken + words <= frame.casterWords
            if hasRoom
            {
                view.values = frame.casterPool + taken
            }

            return hasRoom
        }

        // The gated views have a part of the pool, and the views of the other primitives the rest, which may not hold them all: these then take
        // words of the gated ones, so that both check the end of the pool.
        let isGated = seeding.gates[1] != CutNone
        if isGated and Swag.Shader.atomicAdd(ref .work().gatedPool, words) + words > frame.gatedPool
        {
            return false
        }

        let taken   = Swag.Shader.atomicAdd(ref .work().pool, words)
        let hasRoom = taken + words <= frame.poolWords
        if hasRoom
        {
            view.values = frame.pool + taken
        }

        return hasRoom
    }

    // Measures a gated view against its gate, and writes to its record the classic level that it draws in place of its clusters, and the
    // most indices that its clusters can have.
    //
    // The level is the one within its error at the point of the box of its primitive nearest to the view, or the finest resident one when
    // it is coarser.
    #[Swag.StrictFloat]
    mtd const measureGate(view: *const ClusterView, record: *ResolvedView)
    {
        let gate     = .gateOf(view)
        let isCaster = view.has(CutView.Shadow)
        let local    = LodBox{vectorOf(gate.center), vectorOf(gate.extent)}
        var texels   = 0.0_f32
        if local.extent.x >= 0
        {
            let box   = placeBox(local, view.model)
            let depth = isCaster ? Swag.vecDot(view.depth.xyz, box.center) + view.depth.w - Swag.vecLength(box.extent) * Swag.vecLength(view.depth.xyz)
                        : lodDistance(box.center - view.eye, box.extent, [view.depth.x, view.depth.y, view.depth.z, 0])
            texels = isCaster ? view.pixels / Swag.max(depth, 0.0001) * view.scale : view.pixels * view.scale / Swag.max(depth, 0.0001)
        }

        var level = gate.levels - 1
        while level != 0 and (view.error == 0 or .levelOf(view.gate, level).error * texels > view.error)
        {
            level -= 1
        }

        // Two thirds without an overflow.
        let indices = .levelOf(view.gate, level).measure
        record.limit = indices / 3 * 2 + indices % 3 * 2 / 3

        // A caster draws its classic level with the usual error. The smaller one of the cuts, whose levels overlap, must not ask for a
        // finer level.
        if isCaster
        {
            let error = recordAt!{CutShadow}(bufferAt!{u32}(.views), view.shadow).classicError
            while error > view.error and
                  level + 1 < gate.levels and
                  .levelOf(view.gate, level + 1).error * texels <= error
            {
                level += 1
            }
        }

        record.level  = Swag.max(level, gate.resident)
        record.texels = texels
    }

    // Builds the view of a seed, and tells whether there is one.
    //
    // It has the frustum of the transform of the instance, then of the camera or of the shadow view. A view that finds no room for its values
    // draws its classic level.
    mtd const seedView(index: u32, view: *ClusterView)->bool
    {
        let seed    = .seedOf(index)
        let seeding = .primitiveOf(seed)
        let words   = bufferAt!{u32}(.views)
        let frame   = .frame()
        let isSeen  = seed.view == 0
        if seeding.mesh == CutNone or (not isSeen and (seeding.shadow == CutNone or seeding.gates[0] == CutNone))
        {
            return false
        }

        let hasRoom = .takeValues(seed, seeding, view)
        view.gate = seeding.gates[isSeen ? 1 : 0]
        if not hasRoom and view.gate == CutNone
        {
            return false
        }

        // The rows of the instance, then those of the transform to clip.
        let location = drawRecordLocation(.drawTable, seed.slot)
        let draws    = bufferAt!{F32x4}(location.x)
        for i in 4_u32
        {
            view.model[i] = draws[location.y * DrawRecordVectors + i]
        }

        view.shadow = isSeen ? 0 : frame.shadows + (seed.view - 1) * cast(u32, #sizeof(CutShadow) / 4)
        let base = isSeen ? .frameTable + 8 : view.shadow
        var toClip: Columns4x4
        for i in 4_u32
        {
            toClip[i] = vectorAt(words, base + i * 4)
        }

        view.mesh      = seeding.mesh
        view.slot      = seed.slot
        view.windReach = .windReach(view.slot)
        view.tables    = deref recordAt!{ClusterMesh}(.tables.items(), view.mesh * ClusterMeshWords)
        if not view.tables.groupCount
        {
            return false
        }

        let root = .groupOf(view, view.tables.groupCount - 1)
        clipPlanes(view, toClip, {vectorOf(root.reachLow), vectorOf(root.reachHigh)})
        view.scale     = lodStretch(view.model[0].xyz, view.model[1].xyz, view.model[2].xyz)
        view.demand    = seeding.demand
        if isSeen
        {
            let bucket   = seeding.buckets[seed.primitive & 1]
            let hasDraws = bucket != CutNone
            view.depth      = [toClip[0].w, toClip[1].w, toClip[2].w, frame.cosine]
            view.eye        = vectorOf(frame.lodEye)
            view.pixels     = frame.pixels
            view.error      = frame.error
            view.flags      = hasRoom ? CutView.Resident | (hasDraws ? CutView.Draw : CutView.Measure) | seeding.flags : IsClassic
            view.bucket     = hasDraws ? bucket : 0
            view.visibility = .occlusion != 0 and seeding.visibility != CutNone ? frame.seedBits + seed.slot * frame.seedSlot + seeding.visibility : CutNone
        }
        else
        {
            let shadow = recordAt!{CutShadow}(words, view.shadow)
            view.depth      = vectorAt(words, view.shadow + 16)
            view.eye        = [0, 0, 0]
            view.pixels     = shadow.pixels
            view.error      = shadow.error
            view.flags      = hasRoom ? CutView.Shadow | CutView.Resident | CutView.Draw : CutView.Shadow | IsClassic
            view.bucket     = seeding.shadow + shadow.bucket
            view.visibility = 0
        }

        return true
    }

    // Writes the record of a resolved view.
    mtd const storeView(view: *ClusterView)
    {
        let outputs = .outputs.items()
        let word    = .resolvedWord(view.index)
        let record  = recordTo!{ResolvedView}(outputs, word)
        for i in 6_u32
        {
            storeVector(outputs, word + i * 4, view.planes[i])
        }

        for i in 4_u32
        {
            storeVector(outputs, word + 24 + i * 4, view.model[i])
        }

        storeVector(outputs, word + 40, view.depth)
        if view.windReach > 0
        {
            view.flags &= ~CutView.Cone
        }

        if view.has(CutView.Cone)
        {
            // Every group of the view tests its cones against the camera in the space of the primitive.
            let x  = view.model[0].xyz
            let y  = view.model[1].xyz
            let z  = view.model[2].xyz
            let yz = Swag.vecCross(y, z)
            let determinant = Swag.vecDot(x, yz)
            if determinant == 0
            {
                view.flags &= ~CutView.Cone
            }
            else
            {
                let frame       = .frame()
                let hasEye      = frame.isPerspective != 0
                let v           = hasEye ? vectorOf(frame.eye) - view.model[3].xyz : vectorOf(frame.direction)
                let local       = Swag.vecDot(yz, v)
                let last: F32x3 = [local, Swag.vecDot(Swag.vecCross(z, x), v), Swag.vecDot(Swag.vecCross(x, y), v)]
                let cone        = last / determinant
                storeVector(outputs, word + cast(u32, #offsetof(ResolvedView.cone) / 4), [cone.x, cone.y, cone.z, hasEye ? 1.0_f32 : 0.0_f32])
            }
        }

        record.eye[0]     = view.eye.x
        record.eye[1]     = view.eye.y
        record.eye[2]     = view.eye.z
        record.pixels     = view.pixels
        record.scale      = view.scale
        record.error      = view.error
        record.mesh       = view.mesh
        record.flags      = view.flags
        record.values     = view.values
        record.bucket     = view.bucket
        record.slot       = view.slot
        record.demand     = view.demand
        record.visited    = 0
        record.visibility = view.visibility
        record.isValid    = 1
        record.gate       = view.gate
        record.wanted     = 0
        record.drawn      = 0
        record.shadow     = view.shadow
        record.choice     = 0
        record.missing    = 0
        record.high       = 0
        record.low        = 0
        record.hidden     = 0
        record.descends   = 0
        if view.gate != CutNone
        {
            .measureGate(view, record)
        }
    }

    // Tells whether the first phase reads the visibility of the frame before: its words name the same instance and mesh, with the stamp of
    // that frame.
    mtd const hasHistory(view: *const ClusterView)->bool
    {
        let visibility = .visibility.items()
        return visibility[view.visibility] == view.slot and
               visibility[view.visibility + 1] == view.mesh and
               visibility[view.visibility + 2] + #wrap 1 == .stamp
    }

    // Tells whether the pyramid hides the reach of a group, and keeps it for the next frame.
    mtd const isReachHidden(view: *const ClusterView, group: u32)->bool
    {
        let record     = .groupOf(view, group)
        let visibility = .visibility.items()
        let word       = view.groupBitsOf(group)
        let bit        = 1_u32 << (group % 32)
        let isHidden   = .isBoxHidden({vectorOf(record.reachLow), vectorOf(record.reachHigh)}, view.model, view.windReach)
        if isHidden
        {
            discard Swag.Shader.atomicOr(ref visibility[word], bit)
        }
        else
        {
            discard Swag.Shader.atomicAnd(ref visibility[word], ~bit)
        }

        return isHidden
    }

    // Tells whether the traversal leaves hidden a group that asks to be refined: in the first phase when the frame before hid its reach, which
    // the second phase tests again, and in the second one when the pyramid does.
    //
    // What its descent would draw is in its reach, behind what is drawn. The group stays refined, since it asks itself, so its descent could
    // only raise the values above it, never whether a group is refined.
    mtd const leaves(view: *const ClusterView, group: u32)->bool
    {
        if not .isSecond()
        {
            return .hasHistory(view) and .visibility[view.groupBitsOf(group)] & (1_u32 << (group % 32)) != 0
        }

        let isHidden = .isReachHidden(view, group)
        if isHidden
        {
            discard Swag.Shader.atomicAdd(ref .header().hiddenGroups, 1)
        }

        return isHidden
    }

    // Adds to the record of a gated view the bounds of the indices that its wanted cut would draw below a group that it leaves hidden.
    //
    // Every group below is in the reach, with an error at most that of the groups above it. One asks to be refined only when its error covers
    // more than the view allows at its nearest point, no nearer than that of the reach. So every group that the cut refines below has an
    // error over `upper`, what the view allows at the nearest point of the reach. When the reach is inside every plane of the view, each group
    // below with an error over `lower`, what it allows at the farthest point, asks to be refined, its descent comes to it and every cluster
    // below is in view. The indices of the cut that refines the groups with an error over `e` never grow with `e`
    // ([[Prism.ClusterCutTables.indexBounds]]), so the true ones are between those of these two cuts. The margins cover the rounding.
    //
    // A cluster can be below several groups, so the upper bounds add up, and a lower one holds for the whole cut only on its own.
    #[Swag.StrictFloat]
    mtd const boundHidden(view: *const ClusterView, group: u32)
    {
        let record = .resolvedOf(view.index)
        let pixels = view.pixels * view.scale
        if view.error == 0 or not (pixels > 0)
        {
            discard Swag.Shader.atomicOr(ref record.hidden, Unbounded)
            return
        }

        // A projected distance is at most the depth. A wide reach can go far out of the screen and stay shallow.
        let reach    = widenReach(.groupOf(view, group))
        let placed   = view.placeCorners(reach)
        let offset   = (placed.low + placed.high) * 0.5 - view.eye
        let half     = (placed.high - placed.low) * 0.5
        let forward  = view.depth.xyz
        let nearest  = lodDistance(offset, half, view.depth)
        let farthest = Swag.vecDot(forward, forward) == 0 ? 1.0_f32 : Swag.vecDot(offset, forward) + Swag.vecDot(half, Swag.abs(forward))
        let upper    = view.error * Swag.max(nearest * (1 - ReachMargin), 0.0001) / pixels * (1 - ReachMargin)
        let lower    = view.error * Swag.max(farthest * (1 + ReachMargin), 0.0001) / pixels * (1 + ReachMargin)

        // The indices of the last breakpoint at most `upper`, and of the first one at least `lower`.
        let bounds = recordAt!{ClusterBounds}(.tables.items(), view.tables.bounds + group * ClusterBoundWords)
        let points = bounds.points
        var most   = bounds.leaves
        for point in points
        {
            if cast #bit (f32, bounds.steps[point * 2]) <= upper
            {
                most = bounds.steps[point * 2 + 1]
            }
        }

        let sum = Swag.Shader.atomicAdd(ref record.high, most)
        if sum > 0xFFFFFFFF - most or not (upper >= 0)
        {
            discard Swag.Shader.atomicOr(ref record.hidden, Unbounded)
        }

        discard Swag.Shader.atomicAdd(ref record.hidden, 1)
        let center = reach.low * 0.5 + reach.high * 0.5
        let extent = Swag.max(center - reach.low, reach.high - center)
        for i in 6_u32
        {
            let plane    = view.planes[i]
            let radius   = Swag.abs(plane.x) * extent.x + Swag.abs(plane.y) * extent.y + Swag.abs(plane.z) * extent.z
            let distance = plane.x * center.x + plane.y * center.y + plane.z * center.z - plane.w
            if not (distance - radius > radius * ReachMargin)
            {
                return
            }
        }

        var least = points == 0 ? bounds.leaves : bounds.steps[points * 2 - 1]
        var point = points
        while point > 0
        {
            point -= 1
            if cast #bit (f32, bounds.steps[point * 2]) >= lower
            {
                least = bounds.steps[point * 2 + 1]
            }
        }

        discard Swag.Shader.atomicMax(ref record.low, least)
    }

    mtd const valueOf(view: *const ClusterView, group: u32)->u32 => .outputs[view.values + group]

    // Tells whether the resident cut refines a group.
    mtd const keeps(view: *const ClusterView, group: u32)->bool => .outputs[view.residentOf(group)] != 0

    // Pruning lanes can clear this word while their neighbors read it. Those
    // passes use atomics throughout; the emission pass reads the settled cut.
    mtd const keepsDuringPruning(view: *const ClusterView, group: u32)->bool
    {
        return Swag.Shader.atomicOr(ref .outputs[view.residentOf(group)], 0) != 0
    }

    // Tells whether the traversal of the frame visited a group. The groups below a hidden one can have no visit.
    mtd const isVisited(view: *const ClusterView, group: u32)->bool => .outputs[view.stampOf(group)] == .cutStamp

    // Queues a group with its marks.
    mtd const enqueue(view, entry: u32)
    {
        let at    = Swag.Shader.atomicAdd(ref .work().queued, 1)
        let frame = .frame()
        if at < frame.queueSize
        {
            let outputs = .outputs.items()
            outputs[frame.queue + at * 2]     = view
            outputs[frame.queue + at * 2 + 1] = entry
        }
    }

    // Visits a group once in the frame. The invocation that takes it measures it, adds it to the list of its view, and queues it.
    mtd const visit(view: *const ClusterView, group: u32)
    {
        let outputs = .outputs.items()
        if Swag.Shader.atomicExchange(ref outputs[view.stampOf(group)], .cutStamp) == .cutStamp
        {
            return
        }

        var value  = 0.0_f32
        var marks  = 0_u32
        let record = .groupOf(view, group)
        if view.reaches(record)
        {
            marks = Expands
            let projected = view.projectError(record)
            if projected > view.error
            {
                value = projected
            }

            // A view that descends its hidden groups hides none of those below.
            if value > 0 and view.hides
            {
                let isHidden = not view.descends and .leaves(view, group)
                marks = IsTested | (isHidden ? IsHidden : Expands)
                if isHidden and view.gate != CutNone and not .isSecond()
                {
                    .boundHidden(view, group)
                }
            }
        }

        outputs[view.values + group] = cast #bit (u32, value)
        let place = Swag.Shader.atomicAdd(ref .resolvedOf(view.index).visited, 1)
        outputs[view.listOf(place)] = group
        .enqueue(view.index, group | marks)
    }

    // Tells whether a refined group stays so in the resident cut: the groups that its products belong to do, and each child of it in view is
    // on the GPU or replaced by its producer.
    //
    // Only the groups below a hidden one have no visit. Such a parent, whose products are in the hidden reach, counts as refined, and such a
    // producer does not.
    mtd const canStay(view: *const ClusterView, group: u32)->bool
    {
        let record  = .groupOf(view, group)
        let tables  = .tables.items()
        let parents = view.tables.parents + record.firstParent
        for i in record.parentCount
        {
            let above = tables[parents + i]
            if .isVisited(view, above) and not .keepsDuringPruning(view, above)
            {
                return false
            }
        }

        let resident = view.tables.placements + view.tables.clusterCount * 2
        for child in record.firstChild until record.firstChild + record.childCount
        {
            if .residency[resident + child] != 0
            {
                continue
            }

            let cluster = .clusterOf(view, child)
            if cluster.source != CutNone and
               .isVisited(view, cluster.source) and
               .keepsDuringPruning(view, cluster.source)
            {
                continue
            }

            if view.sees({vectorOf(cluster.low), vectorOf(cluster.high)})
            {
                return false
            }
        }

        return true
    }

    // Returns the arguments of a dispatch of an invocation for each of some entries.
    mtd const entriesOf(count: u32)->[3] u32
    {
        let groups = (count + CutGroup - 1) / CutGroup
        discard Swag.Shader.atomicMax(ref .header().widest, groups)
        return rowsOf(groups)
    }

    mtd const queueLength()->u32 => Swag.min(.work().queued, .frame().queueSize)

    // Returns the first entry of the part of the queue of the step.
    mtd const queueBegin()->u32
    {
        if .step & (SecondPhase | Descent) == 0
        {
            return 0
        }

        return .isSecond() ? .work().phaseBegin : .work().descendBegin
    }

    // Returns the group of an entry of the queue with its marks, and loads its view, or returns `CutNone` past the end.
    mtd const loadEntry(at, end: u32, view: *ClusterView)->u32
    {
        if at >= end
        {
            return CutNone
        }

        let outputs = .outputs.items()
        let queue   = .frame().queue
        .loadView(outputs[queue + at * 2], view)
        return outputs[queue + at * 2 + 1]
    }

    // Returns the entry of the invocation in the part of the queue of the step.
    mtd const loadOwnEntry(view: *ClusterView)->u32 => .loadEntry(.queueBegin() + invocationIndex(), .queueLength(), view)

    // Resolves a view, and queues its root, which every cut refines. A view that draws its classic level for lack of room queues nothing.
    mtd const setupView()
    {
        let index = invocationIndex()
        if index >= .countViews()
        {
            return
        }

        var view: ClusterView
        view.index = index
        if index < .viewCount
        {
            .readView(index, ref view)
        }
        else if not .seedView(index - .viewCount, ref view)
        {
            .resolvedOf(index).isValid = 0
            return
        }

        .storeView(ref view)
        if view.has(IsClassic)
        {
            return
        }

        .openMesh(ref view)
        let root     = view.tables.groupCount - 1
        let isHidden = view.hides and .leaves(ref view, root)
        let outputs  = .outputs.items()
        if isHidden and view.gate != CutNone
        {
            .boundHidden(ref view, root)
        }

        outputs[view.stampOf(root)] = .cutStamp
        outputs[view.values + root] = cast #bit (u32, RootPriority)
        outputs[view.listOf(0)]     = root
        .resolvedOf(index).visited  = 1
        .enqueue(index, root | (view.hides ? IsTested : 0) | (isHidden ? IsHidden : Expands))
    }

    // Tests again a group that the first phase could leave hidden, and queues it when it was hidden and shows.
    //
    // A view that descended its hidden groups has none left, and one that draws its classic level descends none.
    mtd const testGroup()
    {
        var view: ClusterView
        let entry = .loadEntry(invocationIndex(), .work().phaseBegin, ref view)
        if entry == CutNone or not view.hides or entry & IsTested == 0
        {
            return
        }

        let isHidden = .isReachHidden(ref view, entry & GroupMask)
        if entry & IsHidden == 0 or view.descends
        {
            return
        }

        if isHidden
        {
            discard Swag.Shader.atomicAdd(ref .header().hiddenGroups, 1)
        }
        else if view.gate == CutNone or view.choice == ChoseClusters
        {
            discard Swag.Shader.atomicAdd(ref .header().revivedGroups, 1)
            .enqueue(view.index, (entry & GroupMask) | Expands | IsRevived)
        }
    }

    // Queues again a group that an undecided view left hidden. The first entry only asks for its children, and the new one draws them once the
    // view keeps its clusters.
    mtd const requeueHidden()
    {
        var view: ClusterView
        let entry = .loadEntry(invocationIndex(), .work().descendBegin, ref view)
        if entry != CutNone and view.descends and entry & IsHidden != 0
        {
            discard Swag.Shader.atomicAdd(ref .work().descended, 1)
            .enqueue(view.index, (entry & GroupMask) | Expands | IsRevived)
        }
    }

    // Visits the groups that produced the children of an entry of the wave.
    mtd const expandWave()
    {
        var view: ClusterView
        let work  = .work()
        let entry = .loadEntry(work.waveBegin + invocationIndex(), work.waveEnd, ref view)
        if entry == CutNone or entry & Expands == 0
        {
            return
        }

        let record = .groupOf(ref view, entry & GroupMask)
        for child in record.firstChild until record.firstChild + record.childCount
        {
            let source = .clusterOf(ref view, child).source
            if source != CutNone
            {
                .visit(ref view, source)
            }
        }
    }

    // Raises the groups that the products of a group belong to by what it asks. Its value is final when its level comes, and each of them has a
    // visit, since it is above.
    mtd const raiseLevel(level: u32)
    {
        var view: ClusterView
        let entry = .loadOwnEntry(ref view)
        if entry == CutNone
        {
            return
        }

        let record = .groupOf(ref view, entry & GroupMask)
        let value  = .valueOf(ref view, entry & GroupMask)
        if record.level != level or value == 0
        {
            return
        }

        let parents = view.tables.parents + record.firstParent
        for i in record.parentCount
        {
            let above = .tables[parents + i]
            discard Swag.Shader.atomicMax(ref .outputs[view.values + above], value)
        }
    }

    // Gives its value back to the root, and starts the resident cut as the wanted one. A group that is descended again keeps what the first
    // phase decided, which it drew with.
    mtd const startResident()
    {
        var view: ClusterView
        let entry = .loadOwnEntry(ref view)
        if entry == CutNone or entry & IsRevived != 0
        {
            return
        }

        let outputs = .outputs.items()
        let group   = entry & GroupMask
        let isRoot  = group == view.tables.groupCount - 1
        if isRoot
        {
            outputs[view.values + group] = cast #bit (u32, RootPriority)
        }

        outputs[view.residentOf(group)] = view.has(CutView.Resident) and (isRoot or outputs[view.values + group] != 0) ? 1 : 0
    }

    // A group that fails can only cause more failures. Seeing a neighbor before
    // it clears delays propagation to another iteration, which ends only when
    // nothing changed.
    mtd const pruneGroup(view: *const ClusterView, group: u32)->bool
    {
        if not .keepsDuringPruning(view, group) or .canStay(view, group)
        {
            return false
        }

        return Swag.Shader.atomicExchange(ref .outputs[view.residentOf(group)], 0) != 0
    }

    mtd const removeFailing()
    {
        var view: ClusterView
        let entry = .loadOwnEntry(ref view)
        if entry == CutNone or not view.has(CutView.Resident) or entry & IsRevived != 0
        {
            return
        }

        if .pruneGroup(ref view, entry & GroupMask)
        {
            discard Swag.Shader.atomicOr(ref .work().removed, 1)
        }
    }

    // Repeats the residency passes of a view over the groups that it visited until one removes none.
    mtd const convergeView()
    {
        let index = workgroupIndex()
        if index >= .work().views or .resolvedOf(index).isValid == 0
        {
            return
        }

        var view: ClusterView
        .loadView(index, ref view)
        if not view.has(CutView.Resident)
        {
            return
        }

        let outputs = .outputs.items()
        let place   = Swag.Shader.localInvocationId().x
        let visited = .resolvedOf(index).visited
        var hasMore = true
        while hasMore
        {
            if place == 0
            {
                RemovedGroups = 0
            }

            Swag.Shader.workgroupBarrier()
            var at = place
            while at < visited
            {
                let group = outputs[view.listOf(at)]
                if .pruneGroup(ref view, group)
                {
                    discard Swag.Shader.atomicOr(ref RemovedGroups, 1)
                }

                at += CutGroup
            }

            Swag.Shader.memoryBarrier(.Buffer | .Workgroup)
            Swag.Shader.workgroupBarrier()
            hasMore = RemovedGroups != 0
            Swag.Shader.workgroupBarrier()
        }
    }

    // Reserves draws in a run of buckets, and tells whether they fit. `asked` keeps the most draws that the run was asked for, room or not.
    mtd const reserveRun(run, count, room: u32, asked: *u32)->bool
    {
        let outputs = .outputs.items()
        var taken   = Swag.Shader.atomicAdd(ref outputs[run], 0)
        for
        {
            discard Swag.Shader.atomicMax(asked, taken + count)
            if taken + count > room
            {
                return false
            }

            let seen = Swag.Shader.atomicCompareExchange(ref outputs[run], taken, taken + count)
            if seen == taken
            {
                return true
            }

            taken = seen
        }

        return false
    }

    // The word of the cut buffer that counts the run of buckets of the primitive of a gated view, and the first of its classic buckets.
    mtd const runOf(view, shadow, gateWord: u32, isCaster: bool)->U32x2
    {
        let words = bufferAt!{u32}(.views)
        let gate  = recordAt!{CutGate}(words, gateWord)
        if isCaster
        {
            let record = recordAt!{CutShadow}(words, shadow)
            return [record.runs + gate.ordinal, record.classic + gate.classic]
        }

        let seed     = .seedOf(view - .viewCount)
        let mirrored = seed.primitive & 1
        return [.frame().cameraRuns + gate.ordinal * 2 + mirrored, .primitiveOf(seed).classic[mirrored]]
    }

    mtd const feedbackOf(gate: *const CutGate)->*CutFeedback => recordTo!{CutFeedback}(.outputs.items(), gate.feedback)

    // Reserves room for one more cluster of a gated view that keeps its clusters.
    mtd const reserveRoom(view: *const ClusterView)->bool
    {
        let gate = .gateOf(view)
        let run  = .runOf(view.index, view.shadow, view.gate, view.has(CutView.Shadow)).x
        return .reserveRun(run, 1, gate.room, ref .feedbackOf(gate).run)
    }

    // Raises the demand of a cluster to the value of its group.
    mtd const demandCluster(view: *const ClusterView, cluster: u32, value: f32)
    {
        discard Swag.Shader.atomicMax(ref .outputs[view.demand + cluster], cast #bit (u32, Swag.min(value, RootPriority)))
    }

    // Lists the children of a refined group: those that the view needs, as [[Prism.MeshClusterDag.demand]], then those that its cuts draw.
    //
    // A gated view first only counts the indices of its wanted cut and the clusters of its resident one. The gated emit lists them once the gate
    // keeps them, as the second phase does for the groups that it descends. A hidden group draws nothing and only asks for its children, which
    // keep it refined once its reach shows.
    mtd const emitClusters(isGated: bool)
    {
        var view: ClusterView
        let entry = .loadOwnEntry(ref view)
        if entry == CutNone
        {
            return
        }

        let outputs  = .outputs.items()
        let group    = entry & GroupMask
        let value    = cast #bit (f32, outputs[view.values + group])
        let hasGate  = view.gate != CutNone
        let isSecond = .isSecond()
        if value == 0 or
           (isGated and not hasGate) or
           ((isGated or isSecond) and
            hasGate and
            view.choice != ChoseClusters and
            view.choice != ChosePrefetch)
        {
            return
        }

        // A cut that lacks a child improves when it comes. Tell only the levels of the shadows that it covers.
        let isShadow = view.has(CutView.Shadow)
        let isPaged  = view.has(CutView.Resident)
        let isKept   = .keeps(ref view, group)
        if isGated and isShadow and not isKept
        {
            let shadow = recordAt!{CutShadow}(bufferAt!{u32}(.views), view.shadow)
            discard Swag.Shader.atomicOr(ref .feedbackOf(.gateOf(ref view)).lacksClusters, shadow.levelBit)
        }

        let record  = .groupOf(ref view, group)
        let first   = record.firstChild
        let end     = first + record.childCount
        let lists   = not hasGate or isGated or isSecond
        let demands = lists and isPaged and view.demand != CutNone
        if entry & IsHidden != 0
        {
            if demands
            {
                for child in first until end
                {
                    .demandCluster(ref view, child, value)
                }
            }

            return
        }

        // The visibility is that of the frame before when its words name the same instance and mesh.
        let visibility = .visibility.items()
        let occludes   = .occlusion != 0 and view.visibility != CutNone and view.flags & (CutView.Draw | CutView.Shadow) == CutView.Draw
        let isKnown    = occludes and .hasHistory(ref view)
        let resolved   = .resolvedOf(view.index)
        let isRoot     = group == view.tables.groupCount - 1
        var cone: F32x4
        if view.has(CutView.Cone)
        {
            cone = [resolved.cone[0], resolved.cone[1], resolved.cone[2], resolved.cone[3]]
        }

        var wanted, drawn, faced: u32
        for child in first until end
        {
            let cluster      = .clusterOf(ref view, child)
            let source       = cluster.source
            let isWanted     = source == CutNone or outputs[view.values + source] == 0
            let isPagedDrawn = isKept and (source == CutNone or not .keeps(ref view, source))
            if demands and (isRoot or not isKept or isWanted or isPagedDrawn)
            {
                .demandCluster(ref view, child, value)
            }

            let isDrawn = isPaged ? isPagedDrawn : isWanted
            if view.choice == ChosePrefetch or
               not (isWanted or isDrawn) or
               not view.sees({vectorOf(cluster.low), vectorOf(cluster.high)})
            {
                continue
            }

            if isWanted and not isGated
            {
                wanted += cluster.indices
            }

            if not isDrawn
            {
                continue
            }

            if not view.has(CutView.Draw)
            {
                if not view.has(CutView.Measure)
                {
                    let place = Swag.Shader.atomicAdd(ref .header().drawn, 1)
                    if place < .listCapacity
                    {
                        outputs[.listBase + place * 2]     = view.index
                        outputs[.listBase + place * 2 + 1] = child
                    }
                }

                continue
            }

            let place = recordAt!{ClusterPlace}(.residency.items(), view.tables.placements + child * 2)
            let chunk = place.chunk
            if chunk == CutNone
            {
                continue
            }

            if not lists
            {
                if not isWanted and not isShadow
                {
                    discard Swag.Shader.atomicOr(ref resolved.missing, 1)
                }

                drawn += 1
                continue
            }

            if view.has(CutView.Cone) and view.isBehind(cluster, cone)
            {
                faced += 1
                continue
            }

            // The traversal of the second phase tests its clusters here. The gate only reserved room for those of the first phase: a gated view
            // that finds none for another one leaves it out and asks for more.
            let word = view.bitsOf(child)
            let bit  = 1_u32 << (child % 32)
            if isSecond
            {
                if not .isBoxHidden({vectorOf(cluster.low), vectorOf(cluster.high)}, view.model, view.windReach) and (not hasGate or .reserveRoom(ref view))
                {
                    discard Swag.Shader.atomicOr(ref visibility[word], bit)
                    .appendSecond(view.bucket + chunk, cluster.indices, place.corner, view.slot)
                }

                continue
            }

            // Keep the first-phase draw when a cluster cannot be tested later.
            var isEarly = true
            if occludes and .testCapacity != 0
            {
                let test = Swag.Shader.atomicAdd(ref .header().tested, 1)
                if test < .testCapacity
                {
                    isEarly = not isKnown or visibility[word] & bit != 0
                    outputs[.testBase + test * 2]     = view.index | (isEarly ? IsDrawn : 0)
                    outputs[.testBase + test * 2 + 1] = child
                }
            }

            // A caster moves away from the light by the error of the group that produced its cluster, as in [[Prism.Renderer.addShadowDraws]].
            if isEarly
            {
                let offset = isShadow and source != CutNone ? .groupOf(ref view, source).error * view.scale : 0.0_f32
                discard .appendDraw(view.bucket + chunk, cluster.indices, pageFirstIndex(place.corner), place.corner, view.slot, offset: offset)
            }
        }

        if wanted != 0 and view.index < .viewCount
        {
            discard Swag.Shader.atomicAdd(ref outputs[CutHeaderWords + view.index], wanted)
        }

        if wanted != 0 and hasGate
        {
            discard Swag.Shader.atomicAdd(ref resolved.wanted, wanted)
        }

        if drawn != 0
        {
            discard Swag.Shader.atomicAdd(ref resolved.drawn, drawn)
        }

        if faced != 0
        {
            discard Swag.Shader.atomicAdd(ref .header().faced, faced)
        }
    }

    // Clears the visibility that the first phase read, for the second one: the words of the children of a refined group, the only ones that a cut
    // reads. A bit left from an older frame only lets a cluster draw in the first phase.
    mtd const clearVisibility()
    {
        // Emission is complete. A nonempty late list had at least one queued group,
        // so the first invocation can size its dispatch. The reset covers an empty queue.
        if not .isSecond() and invocationIndex() == 0
        {
            let count = Swag.min(.header().tested, .testCapacity)
            let groups = (count + CutGroup - 1) / CutGroup
            let rows = Swag.max((groups + CutRow - 1) / CutRow, 1)
            .work().lateTests = [(groups + rows - 1) / rows, rows, 1]
        }

        var view: ClusterView
        let entry = .loadOwnEntry(ref view)
        if entry == CutNone or
           .occlusion == 0 or view.visibility == CutNone or
           view.flags & (CutView.Draw | CutView.Shadow) != CutView.Draw
        {
            return
        }

        let visibility = .visibility.items()
        let group      = entry & GroupMask
        if .valueOf(ref view, group) != 0
        {
            let record = .groupOf(ref view, group)
            for word in view.bitsOf(record.firstChild) to view.bitsOf(record.firstChild + record.childCount - 1)
            {
                visibility[word] = 0
            }
        }

        if group == view.tables.groupCount - 1
        {
            visibility[view.visibility]     = view.slot
            visibility[view.visibility + 1] = view.mesh
            visibility[view.visibility + 2] = .stamp
        }
    }

    // Decides between the clusters of a gated view and its classic level, which it appends to its bucket.
    //
    // It keeps its clusters when its wanted cut has no more indices than its limit, and when its run of buckets has room for every cluster of
    // its resident cut. A view that left groups hidden only counted the groups that it visited. The bounds of the others settle the choice when
    // the wanted cut has more than the limit at the least, or no more at the most. A view that they leave undecided descends its hidden groups,
    // then the gate decides again, with `isFinal`, from the whole cut. The second phase reserves its own room for the clusters of the hidden
    // groups that show.
    mtd const gateView(isFinal: bool)
    {
        let index = invocationIndex()
        if index < .viewCount or index >= .countViews()
        {
            return
        }

        let record = .resolvedOf(index)
        if record.isValid == 0 or record.gate == CutNone or record.choice != 0
        {
            return
        }

        let gate      = recordAt!{CutGate}(bufferAt!{u32}(.views), record.gate)
        let feedback  = .feedbackOf(gate)
        let isCaster  = record.flags & CutView.Shadow != 0
        let hasValues = record.flags & IsClassic == 0
        let runs      = .runOf(index, record.shadow, record.gate, isCaster)
        let wanted    = record.wanted
        let limit     = record.limit
        let hidden    = record.hidden
        var isCheaper = hasValues and wanted <= limit
        if hasValues and hidden != 0 and not isFinal
        {
            let most = record.high
            if Swag.max(wanted, record.low) > limit
            {
                isCheaper = false
            }
            else if hidden & Unbounded == 0 and most <= 0xFFFFFFFF - wanted and wanted + most <= limit
            {
                isCheaper = true
            }
            else
            {
                record.descends = 1
                discard Swag.Shader.atomicAdd(ref .work().undecided, 1)
                return
            }

            discard Swag.Shader.atomicAdd(ref .work().decided, 1)
        }

        // A coarser cluster that stands for missing ones can be far from the wanted cut. Draw the original level when it is there, while they
        // are streamed.
        var level      = record.level
        let prefetches = isCheaper and not isCaster and level == 0 and record.missing != 0
        if isCheaper and
           not prefetches and
           .reserveRun(runs.x, record.drawn, gate.room, ref feedback.run)
        {
            record.choice = ChoseClusters
            return
        }

        if not isCaster
        {
            level = .cameraClassicLevel(index, record, gate)
        }

        // A caster moves away from the light by the error of its level, as in [[Prism.Renderer.shadowLevel]].
        record.choice = prefetches ? ChosePrefetch : ChoseClassic
        let classic = .levelOf(record.gate, level)
        let offset  = isCaster ? classic.error * record.scale : 0.0_f32
        discard .appendDraw(runs.y + level, classic.indices, classic.first, 0, record.slot, offset: offset, writeOffset: isCaster)

        // What it drew is streamed as the draws of the CPU ask: the texels of its measure and its level.
        discard Swag.Shader.atomicAdd(ref feedback.classic, 1)
        if not hasValues or (isCheaper and not prefetches)
        {
            discard Swag.Shader.atomicAdd(ref feedback.overflow, 1)
        }

        discard Swag.Shader.atomicMax(ref feedback.texels, cast #bit (u32, record.texels))
        let finest = isCaster ? gate.levels - level : Swag.max(1_u32, gate.levels - level - gate.classic)
        discard Swag.Shader.atomicMax(ref feedback.level, finest)
        if isCaster and level != 0 and level == gate.resident
        {
            discard Swag.Shader.atomicOr(ref feedback.lacksLevels, recordAt!{CutShadow}(bufferAt!{u32}(.views), record.shadow).levelBit)
        }
    }

    // Remembers the camera's classic level, without changing how the gate weighs the cluster cut.
    // The usual error still refines immediately; a coarser level needs the smaller exit error.
    #[Swag.StrictFloat]
    mtd const cameraClassicLevel(index: u32, record: *const ResolvedView, gate: *const CutGate)->u32
    {
        let frame = .frame()
        var level = record.level
        if not frame.classicStride or gate.levels <= 1
        {
            return level
        }

        let seed       = .seedOf(index - .viewCount)
        let at         = seed.slot * frame.classicStride + .primitiveOf(seed).classicSlot
        let flags      = cullRecordAt(frame.cullTable, seed.slot).extent.w
        let generation = cast #bit (u32, flags) & SlotGeneration
        let history    = writableAt!{u32}(frame.classicHistory)
        let saved      = history[at]
        let previous   = saved & ~SlotGeneration  // One-based, zero for an untouched entry.
        if (saved & SlotGeneration) == generation and previous > gate.resident and previous <= level
        {
            let allowed = frame.error * (1 - frame.hysteresis)
            while level >= previous and (allowed == 0 or .levelOf(record.gate, level).error * record.texels > allowed)
            {
                level -= 1
            }
        }

        history[at] = generation | (level + 1)
        return level
    }

    // Runs a step of one invocation, which sets the dispatch of the next ones.
    mtd const setDispatches(step, argument: u32)
    {
        let work   = .work()
        let header = .header()
        let length = .queueLength()
        switch step
        {
        case cast(u32, ClusterCutStep.WaveArgs):
            let begin = work.waveEnd
            work.waveBegin = begin
            work.waveEnd   = length
            work.wave      = .entriesOf(length - begin)

        case cast(u32, ClusterCutStep.QueueArgs):
            work.whole        = .entriesOf(length)
            header.visited    = length - work.descended
            header.gatedSeeds = work.gatedSeeds
            header.gatedPool  = work.gatedPool
            work.views        = .countViews()

        case cast(u32, ClusterCutStep.PassArgs):

            // A pass runs first, then again only after one that removed a group.
            let runs = argument != 0 or work.removed != 0
            for i in 3
            {
                work.residency[i] = runs ? work.whole[i] : 0
            }

            work.removed = 0

        case cast(u32, ClusterCutStep.ViewArgs):
            let runs = work.removed != 0
            work.converge = rowsOf(runs ? work.views : 0)
            if runs
            {
                header.converged += 1
            }

        case cast(u32, ClusterCutStep.Phase):
            work.phaseBegin = length
            work.waveEnd    = length

        case cast(u32, ClusterCutStep.PhaseArgs):
            work.whole     = .entriesOf(length - work.phaseBegin)
            header.visited = length - header.revivedGroups - work.descended

        case cast(u32, ClusterCutStep.Descend):
            work.descendBegin = length
            work.waveEnd      = length

        default:
            work.whole = .entriesOf(length - work.descendBegin)
        }
    }
}

// Sets the planes of the frustum of a view, from its transform and the one to clip, as [[Prism.Frustum3.fromMatrix]] of their product.
#[Swag.StrictFloat]
private func clipPlanes(view: *ClusterView, toClip: Columns4x4, bounds: CornerBox)
{
    // The columns of the product.
    let m        = view.model
    let a: F32x4 = [m[0].x, m[1].x, m[2].x, m[3].x]
    let b: F32x4 = [m[0].y, m[1].y, m[2].y, m[3].y]
    let c: F32x4 = [m[0].z, m[1].z, m[2].z, m[3].z]
    let d: F32x4 = [m[0].w, m[1].w, m[2].w, m[3].w]
    let x        = a * toClip[0].x + b * toClip[1].x + c * toClip[2].x + d * toClip[3].x
    let y        = a * toClip[0].y + b * toClip[1].y + c * toClip[2].y + d * toClip[3].y
    let z        = a * toClip[0].z + b * toClip[1].z + c * toClip[2].z + d * toClip[3].z
    let w        = a * toClip[0].w + b * toClip[1].w + c * toClip[2].w + d * toClip[3].w
    // A vertex first rounds its world position, even when the composed
    // plane cancels the translation. Bound the rounding in clip units.
    let p     = Swag.max(Swag.abs(bounds.low), Swag.abs(bounds.high)) + view.windReach
    let world = Swag.abs(m[0]) * p.x + Swag.abs(m[1]) * p.y + Swag.abs(m[2]) * p.z + Swag.abs(m[3])
    let clip  = Swag.abs(toClip[0]) * world.x + Swag.abs(toClip[1]) * world.y + Swag.abs(toClip[2]) * world.z + Swag.abs(toClip[3]) * world.w
    let guard = (clip.xyz + clip.w) * CutView.ClipRoundoff
    let dx: F32x4 = [0, 0, 0, guard.x]
    let dy: F32x4 = [0, 0, 0, guard.y]
    let dz: F32x4 = [0, 0, 0, guard.z]
    view.planes[0] = unitPlane(x + w + dx)
    view.planes[1] = unitPlane(w - x + dx)
    view.planes[2] = unitPlane(y + w + dy)
    view.planes[3] = unitPlane(w - y + dy)
    view.planes[4] = unitPlane(z + w + dz)
    view.planes[5] = unitPlane(w - z + dz)
}

// Runs a step of the cut.
#[Swag.Shader.Compute(64)]
func cutClusters(push: ClusterCutPush)
{
    let step     = push.step & 0x3F
    let argument = push.step >> 8
    switch step
    {
    case cast(u32, ClusterCutStep.Setup):
        push.setupView()

    case cast(u32, ClusterCutStep.Expand):
        push.expandWave()

    case cast(u32, ClusterCutStep.Raise):
        push.raiseLevel(argument)

    case cast(u32, ClusterCutStep.Resident):
        push.startResident()

    case cast(u32, ClusterCutStep.Remove):
        push.removeFailing()

    case cast(u32, ClusterCutStep.Converge):
        push.convergeView()

    case cast(u32, ClusterCutStep.Emit), cast(u32, ClusterCutStep.GatedEmit):
        push.emitClusters(step == cast(u32, ClusterCutStep.GatedEmit))

    case cast(u32, ClusterCutStep.Clear):
        push.clearVisibility()

    case cast(u32, ClusterCutStep.Gate):
        push.gateView(argument != 0)

    case cast(u32, ClusterCutStep.Test):
        push.testGroup()

    case cast(u32, ClusterCutStep.Requeue):
        push.requeueHidden()

    default:
        if invocationIndex() == 0
        {
            push.setDispatches(step, argument)
        }
    }
}
