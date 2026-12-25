#global internal

using Core, Core.Math, Core.Math.Geometry

// One view of the hierarchy of one instance, as the cluster cut pass reads it: the
// [[MeshClusterView]] of the instance, the mesh whose hierarchy it cuts, where the pass writes the
// value of each group and, for a view that draws, where the clusters it draws go.
struct ClusterCutView
{
    planes: [6] Vector4     // Planes of the frustum in the primitive's local space: normal, then distance.
    rows:   [4] Vector4     // Rows of the transform, for row vectors.
    depth:  Vector4
    eye:    Vector3
    pixels: f32
    scale:  f32
    error:  f32
    mesh:   u32     // Entry of [[ClusterCutTables.meshes]].
    flags:  u32     // `Shadow`, `Resident`, `Draw`, `Measure` and `Cone`.
    refine: u32     // Word of the cut buffer where the value of each group goes, then whether the resident cut refines it; set by [[GpuClusterCut.prepare]].
    bucket: u32     // With `Draw`, the bucket of the instance's primitive and mirroring for the first chunk of the page pool.
    slot:   u32     // With `Draw`, the instance slot the draws place.
    demand: u32     // Word of the cut buffer where the demand of each cluster of its mesh goes, `NoDemand` for none; set by [[GpuClusterCut.prepare]].
}

#assert(#sizeof(ClusterCutView) == 56 * #sizeof(u32))

impl ClusterCutView
{
    const Shadow   = 1_u32      // Distances are measured along `depth` rather than from `eye`.
    const Resident = 2_u32      // The view draws the cut of the resident pages.
    const Draw     = 4_u32      // The clusters drawn go to the indirect draws of the buckets, not to the drawn list.
    const Measure  = 8_u32      // The view only counts its wanted indices: it lists no cluster.
    const Cone     = 16_u32     // The view leaves out the clusters whose triangles all face away from the camera, by their normal cone: its passes cull back faces.

    // Marks a view that asks for no cluster.
    const NoDemand = Swag.U32.Max

    // Returns the record of `view` for the hierarchy of mesh `mesh`.
    func of(view: MeshClusterView, mesh: u32)->ClusterCutView
    {
        var result: #returntype
        let frustum = view.frustum
        let planes  = [frustum.left, frustum.right, frustum.bottom, frustum.top, frustum.near, frustum.far]
        for plane, index in planes
        {
            result.planes[index] = {plane.normal.x, plane.normal.y, plane.normal.z, plane.distance}
        }

        for row in 4
        {
            let m = view.transform.m
            result.rows[row] = {m[row, 0], m[row, 1], m[row, 2], m[row, 3]}
        }

        result.depth  = view.depth
        result.eye    = view.eye
        result.pixels = view.pixels
        result.scale  = view.scale
        result.error  = view.error
        result.mesh   = mesh
        result.flags  = (view.shadow ? Shadow : 0) | (view.resident ? Resident : 0)
        return result
    }
}

// Where the page of one cluster lies in the page pool ([[ClusterPagePool]]).
struct ClusterPlacement
{
    corner: u32     // Corner address of the page ([[ClusterPagePlace.corner]]).
    chunk:  u32 = ClusterPagePool.NoChunk
}

// Where the hierarchy of one mesh lies in the tables of [[ClusterCutTables]].
struct ClusterCutMesh
{
    groups:       u32     // Word of its first group record.
    groupCount:   u32
    clusters:     u32     // Word of its first cluster record.
    clusterCount: u32
    residency:    u32     // Word of the residency table where its groups' bits start, then its clusters' placements, then their bits.
}

// The cluster hierarchies of a renderer as the cluster cut pass reads them (std.prism.012), and the
// pipelines of the pass.
//
// The tables hold, for each mesh, a header, its groups (box of their children, error, run of
// parents, level, children, and the box they reach, [[MeshClusterGroup.reach]]), the runs of
// parents, and its clusters (box, producing group, parent group, indices, normal cone). They
// change only when a hierarchy is read.
//
// The residency table holds, for each mesh, one word per group, set when every child of the group
// and of every group above it is on the GPU, then the placement of each cluster in the page pool:
// its first index and its chunk, then one word per cluster, set when it is on the GPU, in the pool
// when there are placements. Clusters are resident one by one (std.prism.012): the pass keeps a
// group of the wanted cut refined while every group its products belong to is, and each child of
// it in view is resident or replaced by its refined producer, as [[MeshClusterDag.keepResident]]
// does, so a group's word is enough but not needed for it to refine. A mesh's words are rewritten
// when one of its clusters arrives or leaves, in order with the frames submitted before.
//
// The level of a group is one more than the largest level of the groups that produced its
// children, so the pass raises the groups level by level, each group's value being final when
// its level comes.
struct ClusterCutTables
{
    tables:         ElementArray
    residency:      ElementArray
    meshes:         Array!{ClusterCutMesh}
    residencyWords: Array!{u32}
    dirty:          HashSet!{u32}          // Meshes whose residency the GPU has not received.
    revision:       u64                    // Revision of the hierarchies the tables hold.
    levels:         u32                    // The most levels of a hierarchy, which bound the waves of the cut's traversal.
    pipelines:      [3] PipelineHandle     // The reset, the cut, then the occlusion test of the second phase.
}

impl ClusterCutTables
{
    private const Source = #run shaderText(#include("shaders/clustercut.comp"))

    // Words of a mesh header, a group record and a cluster record in the tables.
    const MeshWords    = 9_u32
    const GroupWords   = 18_u32
    const ClusterWords = 16_u32

    // Words of the bounds of the indices below each group ([[indexBounds]]): the breakpoints it
    // keeps, the indices the cut draws below them all, then each breakpoint and the indices the
    // cut draws from it on. A mesh header names `NoBounds` for a hierarchy that has none.
    const BoundWords  = 32_u32
    const BoundPoints = 15_u64
    const NoBounds    = Swag.U32.Max

    // Writes the tables of hierarchies `dags`, mesh `n` of the cut being `dags[n]`, which may be
    // empty, and their residency, every cluster in the pool where its group is resident.
    mtd build(device: IDevice, dags: [..] const (*const MeshClusterDag)) fail
        where ends .meshes
        where ends .residencyWords
    {
        .meshes.clear()
        .residencyWords.clear()
        .dirty.clear()
        .dirty.reserve(dags.count)
        .levels = 0
        var words: Array!{u32}
        words.resize(dags.count * MeshWords)

        var levels: Array!{u32}
        for dag, number in dags
        {
            let groupCount   = cast(u32, dag.groups.count)
            let clusterCount = cast(u32, dag.clusters.count)
            let groups       = cast(u32, words.count)
            let parents      = groups + groupCount * GroupWords
            let clusters     = parents + cast(u32, dag.parents.count)
            let residency    = cast(u32, .residencyWords.count)
            .meshes.add({groups, groupCount, clusters, clusterCount, residency})
            .residencyWords.resize(residency + groupCount + clusterCount * 3)

            // Each group is one level above the groups that produced its children; a cluster
            // comes after every cluster of the group that produced it.
            levels.clear()
            levels.resize(groupCount)
            var levelCount = groupCount ? 1_u32 : 0
            for cluster in dag.clusters where cluster.source != MeshPageCook.NoGroup
            {
                levels[cluster.group] = Math.max(levels[cluster.group], levels[cluster.source] + 1)
                levelCount = Math.max(levelCount, levels[cluster.group] + 1)
            }

            .levels = Math.max(.levels, levelCount)
            let header = number * MeshWords
            words[header]     = groups
            words[header + 1] = groupCount
            words[header + 2] = parents
            words[header + 3] = clusters
            words[header + 4] = clusterCount
            words[header + 5] = levelCount
            words[header + 6] = residency
            words[header + 7] = residency + groupCount
            words[header + 8] = NoBounds

            for group, index in dag.groups
            {
                let bounds = group.bounds
                let reach  = group.reach
                words.add([cast #bit (u32, bounds.min.x), cast #bit (u32, bounds.min.y), cast #bit (u32, bounds.min.z),
                           cast #bit (u32, bounds.max.x), cast #bit (u32, bounds.max.y), cast #bit (u32, bounds.max.z),
                           cast #bit (u32, group.error), group.firstParent, group.parentCount, levels[index],
                           group.firstChild, group.childCount,
                           cast #bit (u32, reach.min.x), cast #bit (u32, reach.min.y), cast #bit (u32, reach.min.z),
                           cast #bit (u32, reach.max.x), cast #bit (u32, reach.max.y), cast #bit (u32, reach.max.z)])
            }

            words.add(dag.parents.toSlice())
            for cluster in dag.clusters
            {
                let bounds = cluster.bounds
                let cone   = cluster.cone
                words.add([cast #bit (u32, bounds.min.x), cast #bit (u32, bounds.min.y), cast #bit (u32, bounds.min.z),
                           cast #bit (u32, bounds.max.x), cast #bit (u32, bounds.max.y), cast #bit (u32, bounds.max.z),
                           cluster.source, cluster.group, cluster.indexCount, 0, 0, 0,
                           cast #bit (u32, cone.x), cast #bit (u32, cone.y), cast #bit (u32, cone.z), cast #bit (u32, cone.w)])
            }

            let bounds = indexBounds(dag)
            if bounds.count
            {
                words[header + 8] = cast(u32, words.count)
                words.add(bounds.toSlice())
            }

            discard .setResidency(cast(u32, number), dag, [])
        }

        .dirty.clear()
        try .tables.write(device, elementsOf(ref words))
        try .residency.write(device, elementsOf(ref .residencyWords))
    }

    // Returns, for each group of `dag`, `BoundWords` words that bound the indices the wanted cut
    // draws below it (std.prism.135), which the cut reads for a group it leaves hidden in a gated
    // view; none when the hierarchy does not allow them.
    //
    // Call `D(H)` the group `H` and every group below it, and `S(H, e)` the clusters whose parent
    // lies in `D(H)` and is `H` or has an error over `e`, and whose producer, if any, has an error
    // of at most `e`: the cut of `D(H)` that refines exactly the groups whose error exceeds `e`,
    // `H` always. Its indices do not grow with `e`: refining one more group adds its children and
    // takes away its products, and a group's products never hold more indices than its children,
    // which this checks, as it checks that no group's error exceeds that of a group its products
    // are children of. Any set of refined groups of `D(H)` that holds `H` and is closed toward `H`
    // then draws no more indices below `H` than the set of every group of error over `e` when it
    // lies inside it, and no fewer when it holds it. The words keep `S(H, e)` at up to
    // `BoundPoints` errors of `D(H)`, ascending, from the least to the greatest: its indices for
    // any `e` lie between the value at the last breakpoint at most `e` (or all the leaves below,
    // before the first) and the value at the first breakpoint at least `e` (past the last, the
    // value at the last: the children of `H`).
    func indexBounds(dag: *const MeshClusterDag)->Array!{u32}
    {
        var result: #returntype
        let groupCount = dag.groups.count
        var children, products: Array!{u64}
        children.resize(groupCount)
        products.resize(groupCount)
        for cluster in dag.clusters
        {
            children[cluster.group] += cluster.indexCount
            if cluster.source == MeshPageCook.NoGroup
            {
                continue
            }

            products[cluster.source] += cluster.indexCount
            if dag.groups[cluster.source].error > dag.groups[cluster.group].error
            {
                return result
            }
        }

        for index in groupCount where products[index] > children[index]
        {
            return result
        }

        result.resize(groupCount * BoundWords)
        var marks:  Array!{u64}
        var below:  Array!{u32}
        var errors: Array!{f32}
        marks.resize(groupCount)
        for top in groupCount
        {
            // The groups below `top`, each once.
            let group = cast(u32, top)
            below.clear()
            below.add(group)
            marks[top] = top + 1
            var at = 0_u64
            while at < below.count
            {
                for cluster in dag.childrenOf(below[at]) where cluster.source != MeshPageCook.NoGroup and marks[cluster.source] != top + 1
                {
                    marks[cluster.source] = top + 1
                    below.add(cluster.source)
                }

                at += 1
            }

            // The distinct errors below it, of which the breakpoints are spread from the least
            // to the greatest.
            errors.clear()
            for other in below where other != group
            {
                errors.add(dag.groups[other].error)
            }

            Slice.sort(errors.toSlice())
            var distinct = 0_u64
            for error in errors where not distinct or error != errors[distinct - 1]
            {
                errors[distinct] = error
                distinct         += 1
            }

            // The indices of `S(top, e)`, or with `leaves`, of the leaves below `top`: the cut below
            // every error.
            func indicesAt(dag: *const MeshClusterDag, below: [..] const u32, group: u32, e: f32, leaves: bool)->u64
            {
                var total = 0_u64
                for parent in below
                {
                    let open = leaves or parent == group or dag.groups[parent].error > e
                    if not open
                    {
                        continue
                    }

                    for cluster in dag.childrenOf(parent)
                    {
                        let drawn = cluster.source == MeshPageCook.NoGroup or (not leaves and dag.groups[cluster.source].error <= e)
                        total += drawn ? cluster.indexCount : 0
                    }
                }

                return total
            }

            let points     = Math.min(distinct, BoundPoints)
            let belowSlice = below.toSlice()
            let words      = result.toSlice()[top * BoundWords until (top + 1) * BoundWords]
            words[0] = cast(u32, points)
            words[1] = cast(u32, Math.min(indicesAt(dag, belowSlice, group, 0, true), Swag.U32.Max))
            for point in points
            {
                // Fine groups greatly outnumber coarse ones. Reserve more
                // breakpoints near the root so a distant hidden view can
                // settle its gate without descending the entire hierarchy.
                let tail  = points - 1 - point
                let rank  = distinct <= points ? tail : Math.max(tail, tail * tail * (distinct - 1) / ((points - 1) * (points - 1)))
                let index = distinct - 1 - rank
                let error = errors[index]
                words[2 + point * 2] = cast #bit (u32, error)
                words[3 + point * 2] = cast(u32, Math.min(indicesAt(dag, belowSlice, group, error, false), Swag.U32.Max))
            }
        }

        return result
    }

    // Sets the residency of mesh `mesh`, whose hierarchy is `dag` and whose clusters lie at
    // `placements` in the page pool, for the next upload. A cluster counts as resident when it is
    // and, with placements, when it is in the pool. Returns whether a word changed.
    mtd setResidency(mesh: u32, dag: *const MeshClusterDag, placements: [..] const ClusterPlacement)->bool
    {
        let entry   = .meshes[mesh]
        let base    = entry.residency
        let bits    = base + entry.groupCount + entry.clusterCount * 2
        var changed = false
        for cluster, index in dag.clusters
        {
            let resident = cluster.resident and (not placements.count or placements[index].chunk != ClusterPagePool.NoChunk)
            let word     = resident ? 1_u32 : 0
            let at       = bits + cast(u32, index)
            changed = changed or .residencyWords[at] != word
            .residencyWords[at] = word
        }

        for index in dag.groups.count
        {
            let number   = cast(u32, dag.groups.count - 1 - index)
            let group    = ref dag.groups[number]
            var resident = true
            for child in group.firstChild until group.firstChild + group.childCount where .residencyWords[bits + child] == 0
            {
                resident = false
            }

            for parent in dag.parentsOf(number) where .residencyWords[base + parent] == 0
            {
                resident = false
            }

            let word = resident ? 1_u32 : 0
            changed = changed or .residencyWords[base + number] != word
            .residencyWords[base + number] = word
        }

        let words = base + entry.groupCount
        for placement, index in placements
        {
            let at = words + cast(u32, index) * 2
            changed = changed or
                      .residencyWords[at] != placement.corner or
                      .residencyWords[at + 1] != placement.chunk
            .residencyWords[at]     = placement.corner
            .residencyWords[at + 1] = placement.chunk
        }

        if changed
        {
            discard .dirty.add(mesh)
        }

        return changed
    }

    // Reports whether the resident cut of mesh `mesh` refines group `group` wherever the wanted
    // cut does: whether its children and those of the groups above it are resident.
    mtd const isResident(mesh, group: u32)->bool => .residencyWords[.meshes[mesh].residency + group] != 0

    // Writes the residency of the meshes that changed since the last upload.
    mtd upload(device: IDevice) fail
        where ends .residencyWords
    {
        let all = elementsOf(ref .residencyWords)
        for mesh in .dirty
        {
            // Whole elements of four words cover the mesh's words.
            let entry = .meshes[mesh]
            let first = entry.residency / 4
            let end   = (entry.residency + entry.groupCount + entry.clusterCount * 3 + 3) / 4
            try .residency.writeAt(device, first, all[first until end])
        }

        .dirty.clear()
    }

    private const Modes: [3] string = ["CLUSTER_CUT_RESET", "CLUSTER_CUT_TEST", "CLUSTER_CUT_OCCLUSION"]

    private func stage(mode: string)->String
    {
        var source = String.from("#version 450\n#define ")
        source += mode
        source += "\n"
        source += #run shaderText(#include("shaders/lod.glsl"))
        source += Source
        return source
    }

    // The first resident page can arrive mid-frame. Start its three compute
    // stages with instance culling to avoid compiling on that draw.
    func queuePipelines(device: *VulkanDevice)
        where ends any DebugDraw.Hud.groups
        where ends device
    {
        for mode in Modes
        {
            let source = stage(mode)
            device.prepareComputePipeline({shaders: {glslCompute: source, name: "clustercut.comp"}, pushConstantBytes: cast(u32, #sizeof(ClusterCutConstants))})
        }
    }

    // Keep conventional draws until the whole cut is ready.
    mtd adoptPipelines(device: *VulkanDevice)
    {
        for mode, index in Modes where not .pipelines[index].isValid()
        {
            let source = stage(mode)
            .pipelines[index] = device.adoptCompute({shaders: {glslCompute: source, name: "clustercut.comp"}, pushConstantBytes: cast(u32, #sizeof(ClusterCutConstants))})
            if not .pipelines[index].isValid()
            {
                break
            }
        }
    }

    mtd const ready()->bool => .pipelines[2].isValid()

    // Creates the pipelines of the pass, once: the reset, the cut, then the occlusion test.
    mtd preparePipelines(device: IDevice) fail
    {
        if .ready()
        {
            return
        }

        defer #fail
        {
            for ref pipeline in .pipelines
            {
                device.destroyPipeline(deref pipeline)
                deref pipeline = {}
            }
        }

        for mode, index in Modes where not .pipelines[index].isValid()
        {
            let source = stage(mode)
            .pipelines[index] = try device.createComputePipeline({shaders: {glslCompute: source, name: "clustercut.comp"}, pushConstantBytes: cast(u32, #sizeof(ClusterCutConstants))})
        }
    }

    mtd release(device: IDevice)
    {
        for ref pipeline in .pipelines
        {
            device.destroyPipeline(deref pipeline)
            deref pipeline = {}
        }

        .tables.release(device)
        .residency.release(device)
        .meshes.clear()
        .residencyWords.clear()
        .dirty.clear()
        .revision = 0
        .levels   = 0
    }
}

// The indirect draws of one bucket in the cut buffer: the word of their count, of their first
// argument record and of the instance slot of each, and how many it holds at most.
struct ClusterCutBucket
{
    count:      u32
    commands:   u32
    slots:      u32
    capacity:   u32
    meshRecord: u32     // Word of the arguments of its mesh task draw: a task workgroup per 32 draws.
}

// The cut of cluster hierarchies on the GPU for the frames of one view (std.prism.012): the rule
// of [[MeshClusterDag.cut]], [[MeshClusterDag.drawn]] and [[MeshClusterDag.demand]] for every
// instance and view of a frame in one compute pass, `shaders/clustercut.comp`, over the tables
// of [[ClusterCutTables]].
//
// The pass works on one queue of (view, group) entries shared by every view (std.prism.098): a
// setup resolves each view and queues its root, waves expand the queue level by level, then
// passes over the whole queue raise the values, remove what the resident cut cannot refine and
// list the clusters each cut draws. Each step is an indirect dispatch of one invocation per entry
// it works on, so a view of many groups spreads over as many workgroups as many views do
// ([[ClusterCutStep]]).
//
// Each frame slot has the views of its frame and the table of its buckets, written by the CPU in
// upload memory, and a cut buffer in device memory: the length of the drawn list, the length of
// the list of clusters the second phase of occlusion tests, and spare words,
// the indices of the wanted cut of each view, the demand of each cluster of every mesh when a
// resident view asks for clusters, the count of draws of each bucket, the arguments of the mesh
// task draw of each bucket (a task workgroup per 32 draws), the value of each group for
// each view then whether its resident cut refines it, the drawn list, a pair (view, cluster) per
// cluster a view without `Draw` draws, with occlusion the list the second phase tests, a pair
// (view, cluster) per cluster in view of a view that draws, then the indexed indirect arguments
// and the instance slots of each bucket. The header, the wanted indices and the demand are copied to a readback buffer of
// the slot, which the CPU reads once the slot's work completes ([[GpuClusterCut.feedback]]).
//
// With occlusion ([[ClusterOcclusion]]), the cut of a view that draws keeps for the first phase
// the clusters in view that were visible in the frame before, and lists every cluster in view,
// after the drawn list, for the second phase ([[ClusterOcclusionPass]]), which tests them against
// the depth pyramid of the first and appends those it finds visible that the first phase did not
// draw to their bucket and to its second list, the buckets after the first ones. The visibility
// of each view lies in a buffer that persists across frames: the instance slot and mesh of the
// view and the stamp of the frame that wrote them, then one bit per cluster of the mesh. A view
// reads its bits only when that header names the same instance and mesh in the frame before, and
// keeps every cluster in view for the first phase otherwise: the history decides only how much
// the first phase draws, never what the frame shows.
//
// The traversal of a seeded camera view that draws also tests the
// reach of each group that asks to be refined against the depth (std.prism.135), so that a
// hidden hierarchy stops its descent at its first groups: the first phase leaves hidden the
// groups the frame before found hidden, from a bit per group after the bits of the clusters, and
// the second phase ([[recordOcclusion]]) tests them again against the pyramid, descends those that
// show and draws what they reach. A hidden group stays refined and draws nothing, so the cut
// outside its reach is the one a full traversal makes, and the frame shows the same pixels.
//
// A gated view hides groups too. Its choice between clusters and its classic level must be the
// one the full cut makes, so the first phase bounds the indices and clusters each hidden group
// would add ([[indexBounds]]), and the Gate step decides each view those bounds settle. The
// [[recordDescent]] steps then descend, for the views they leave undecided only, the hidden groups
// as an unoccluded traversal would, and the Gate step decides those views on their exact counts.
struct GpuClusterCut
{
    frames:    Array!{ClusterCutFrame}     // One per frame slot.
    current:   u32
    pipelines: [3] PipelineHandle      // Those of the tables.
    constants: ClusterCutConstants     // Of the current frame.

    visibility:           BufferHandle     // The visibility of the views of the last frame that occluded.
    visibilityDescriptor: Descriptor
    visibilityCapacity:   u64             // Words.
    stamp:                u32             // Of the last frame that occluded.
    frameCount:           u32             // Frames prepared, which stamp the groups their traversal visits.
    seeded:               bool            // Whether the current frame's instance culling seeds views ([[ClusterSeeding]]).
    levels:               u32             // Waves of the traversal of the current frame: the most levels of a hierarchy.
    resident:             bool            // Whether a view of the current frame asks for the resident cut.
    visited:              u32             // Groups the traversal of the last frame read back visited, over every view: the work of the cut.
    facingAway:           u32             // Clusters in view the normal cones of its views left out.
    widest:               u32             // The most workgroups a step of that frame dispatched.
    viewPasses:           u32             // Whether that frame finished its resident cuts with a workgroup per view.
    gates:                bool            // Whether the current frame gates seeded casters ([[ClusterSeeding.feedbackWords]]).
    hides:                bool            // Whether the traversal of the current frame tests the reach of groups against the depth.
    groupOcclusion:       bool = true     // Whether frames that occlude test the reach of groups against the depth; off only to measure what it saves.
    cameraGates:          bool = true     // Whether the camera's seeded views decide between their clusters and their classic level; off, they always draw their clusters, as a primitive without classic levels does.
}

// The steps of the cut's pass ([[GpuClusterCut.recordTraversal]]), the low byte of
// [[ClusterCutConstants.step]]; a step's argument lies above it.
enum ClusterCutStep: u32
{
    Setup     = 0      // One invocation per view resolves it and queues its root.
    WaveArgs  = 1      // The groups of the next wave: the entries the wave before queued.
    Expand    = 2      // One invocation per entry of the wave visits the producers of its children.
    QueueArgs = 3      // The groups of a dispatch over the whole queue.
    Raise     = 4      // What the groups of one level ask raises the groups above them; argument: the level.
    Resident  = 5      // The resident cut starts as the wanted one.
    PassArgs  = 6      // Whether the next residency pass runs; argument: one for the first.
    Remove    = 7      // A residency pass over the queue.
    Converge  = 8      // A workgroup per view repeats its residency passes until they hold.
    ViewArgs  = 9      // Whether the resident cuts need a workgroup per view.
    Emit      = 10     // One invocation per refined group lists the clusters it draws.
    Clear     = 11     // The visibility bits of the views that occlude give way to the second phase's.
    Gate      = 12     // One invocation per view decides for each gated instance, caster or camera's, between its clusters and its classic level; argument: one once the undecided views descended their hidden groups.
    GatedEmit = 13     // One invocation per refined group of a gated instance that keeps its clusters lists them.
    Phase     = 14     // The second phase of occlusion starts its own part of the queue.
    Test      = 15     // The second phase tests the reach of the groups the first could leave hidden, and queues again those it left hidden that show.
    PhaseArgs = 16     // The groups of a dispatch over the second phase's part of the queue.

    // The descent of the gated camera views whose hidden groups leave their choice undecided
    // (std.prism.135): it starts its own part of the queue, queues again their hidden groups, and
    // the groups of a dispatch over its part.
    Descend     = 17
    Requeue     = 18
    DescendArgs = 19
}

// The camera of a frame as the cut reads it: where the eye is and how the camera projects, for the
// normal cones, its transform to clip, for the depth pyramid and the views the instance culling
// seeds, and how the views of the hierarchies measure their error ([[MeshClusterView]]).
struct ClusterCutCamera
{
    eye:            Vector3
    perspective:    bool
    direction:      Vector3       // Of view, for an orthographic projection.
    viewProjection: Matrix4x4     // For row vectors.
    lodEye:         Vector3       // Point the views measure distances from.
    pixels:         f32           // Pixels a unit at a distance of one covers.
    error:          f32           // Pixels the error of a drawn cluster may cover.
}

// How the instance culling of a frame seeds the camera's views of the hierarchies, and those of the
// shadow views it culls on the GPU (std.prism.098): each instance it keeps of a primitive with a
// seeding appends a seed, its slot, primitive and view, and the cut builds the view of that
// instance itself, so the CPU queues no view per instance or caster.
struct ClusterSeeding
{
    primitives:      [..] const ClusterSeedPrimitive = []     // One per primitive of the renderer; none without seeding.
    shadows:         [..] const ClusterSeedShadow    = []     // One per shadow view whose casters it seeds, in the order of [[ShadowCulling.ordinals]].
    gates:           [..] const u32 = []                      // The gate record of each primitive whose casters it seeds ([[ClusterSeedPrimitive.gate]]).
    feedbackWords:   u64                                      // Words of the feedback of the primitives whose casters it seeds ([[ClusterSeedPrimitive.FeedbackWords]]), after the wanted indices of the views.
    runs:            u64                                      // Words that count the room each such primitive reserved in its run of buckets of each seeded shadow view,
    cameraRuns:      u64                                      // then the room each primitive whose camera views are gated reserved in its runs, unmirrored and mirrored.
    seeds:           u64                                      // Seeds the instance culling may append: `gatedSeeds`, then one per instance slot that places each seeded primitive whose camera views are not gated.
    poolWords:       u64                                      // Words of the values of the camera's seeded views: `gatedPool`, then four per group of the hierarchy of each view of a primitive that is not gated.
    gatedSeeds:      u64                                      // Seeds of the gated views, the camera's and the casters': what earlier frames appended ([[GpuCulling.seedRoom]]), or one per instance slot that places each such primitive in its views.
    gatedPool:       u64                                      // Words of the values of the camera's gated views: what earlier frames asked for ([[GpuCulling.cameraPool]]), or four per group of the hierarchy of each.
    casterPoolWords: u64                                      // Words of the values of the seeded casters, from what earlier frames asked for ([[GpuCulling.casterPool]]).
    seedsFull:       u64                                      // What the gated seeds, the gated values and the casters' values would be with room for every instance slot of every seeded view:
    poolFull:        u64                                      // the measured rooms are shares of them, which hold as the views a frame seeds come and go.
    casterPoolFull:  u64
    tests:           u64     // Clusters those views may list for the second phase of occlusion.
    slots:           u64     // Instance slots of the world,
    slotWords:       u32     // and the words of the visibility of the seeded views of one slot.
    drawTable:       u32     // Buffer table entry of the draw records, where the views read their transforms.
}

// The primitives whose camera views the instance culling of a frame seeds ([[Renderer.refreshClusterSeeds]]),
// and the culling lists that count them as drawn. Each frame slot holds one, decided once its
// frame has drawn, for the frames after it: the residency it reads changes only while a frame
// streams, which no other job then does.
struct ClusterSeedSet
{
    seeds:      Array!{bool}     // Whether the instance culling seeds the views of each primitive.
    count:      u64              // Primitives it seeds.
    primitives: Array!{bool}     // `cullPrimitives` with the seeded primitives,
    meshes:     Array!{bool}     // `cullMeshes` with them,
    revision:   u64              // and the revision of the two lists, never one of `cullRevision`.
    source:     u64              // The `cullRevision` they were built from.
    built:      bool             // Whether the set was decided since its frame slot was created.
}

// The seeding of one primitive ([[ClusterSeeding]]).
struct ClusterSeedPrimitive
{
    mesh:       u32     = ClusterSeedPrimitive.NoMesh       // Entry of [[ClusterCutTables.meshes]]; `NoMesh` when it is not seeded.
    buckets:    [2] u32                                     // Its first bucket unmirrored and mirrored, `NoBucket` when it does not draw: its views then only measure.
    flags:      u32                                         // [[ClusterCutView.Cone]] when its passes cull back faces.
    demand:     u32                                         // Word of its mesh's demand; set by [[GpuClusterCut.prepare]].
    visibility: u32                                         // Word of its visibility in that of an instance slot.
    shadow:     u32     = ClusterSeedPrimitive.NoBucket     // Its first bucket in those of a seeded shadow view, `NoBucket` when its casters are not seeded.
    gate:       u32     = ClusterSeedPrimitive.NoBucket     // Word of the gate record of its casters in [[ClusterSeeding.gates]], `NoBucket` without one.
    camera:     u32     = ClusterSeedPrimitive.NoBucket     // Word of the gate record of its camera views, `NoBucket` without one: they then always draw their clusters.
    classic:    [2] u32 = [ClusterSeedPrimitive.NoBucket, ClusterSeedPrimitive.NoBucket]     // With a camera gate, the bucket of its first classic level unmirrored and mirrored.
    unused:     u32
}

// A gate record ([[ClusterSeeding.gates]]): the number of classic levels of the primitive, its
// finest resident one, the first of its classic buckets in the classic run of a seeded shadow
// view (zero for the camera's), its feedback among the feedback words, the room of each of its
// cluster buckets in a view, its place among the primitives of its runs, the center and half
// extents of its local box, then for each classic level the error and the indices the gate
// measures, and the indices and the first index its draw takes, as words.
// A primitive has one for its casters ([[gate]]) and one for the camera's views ([[camera]]).
// Each seeded caster of the primitive measures with it the classic level within its error, as
// [[Renderer.shadowMeshClusters]] does, and each seeded instance in the camera the classic level
// within the camera's error, as [[Renderer.measureMeshClusters]] does. Either draws that level
// instead of its clusters, the coarser of it and the finest resident one, when its wanted cut
// draws more than two thirds of that level's indices or its run of buckets, or the pool of the
// values of its views, has no room for its clusters (see `shaders/clustercut.comp`). An instance
// that finds no seed draws its finest resident level.
//
// The feedback of each such record, read back after the wanted indices of the views: its
// instances that drew their classic level, those of them that found no room for their clusters,
// the most clusters a run of its buckets was asked for, the largest texels its classic casters
// measured (`f32` bits), and the levels of the primitive minus the finest level they drew, zero
// for none. The last two words mark virtual levels missing cluster and classic
// geometry, respectively. A shared bit for the same level of two lights is conservative.
impl ClusterSeedPrimitive
{
    const GateWords      = 12_u64
    const GateLevelWords = 4_u64
    const GateFeedback   = 3_u64
    const FeedbackWords  = 7_u64
}

#assert(#sizeof(ClusterSeedPrimitive) == 12 * #sizeof(u32))

impl ClusterSeedPrimitive
{
    const NoMesh   = Swag.U32.Max
    const NoBucket = Swag.U32.Max
}

// A shadow view whose casters the instance culling seeds, as the cut measures them: its transform
// from world to clip, and the texels and clip w of [[Renderer.shadowTexels]], with the error the
// casters allow ([[Prism.Renderer.setMeshShadowLevelError]]), as [[Renderer.shadowMeshClusters]]
// measures a caster; the first of its cluster buckets, where each seeded primitive's run starts at
// [[ClusterSeedPrimitive.shadow]]; the first of its classic buckets, one per classic level of each
// seeded primitive; and the first of the words that count the room each seeded primitive
// reserved in its run, among [[ClusterSeeding.runs]].
//
// Nothing of a seeded shadow view outlives its frame: a virtual shadow map's page, whose index
// among the views changes from frame to frame, is described by this record alone.
struct ClusterSeedShadow
{
    viewProjection: Matrix4x4     // For row vectors.
    depth:          Vector4
    pixels:         f32
    error:          f32
    classicError:   f32
    levelBit:       u32
    bucket:         u32
    classic:        u32
    runs:           u32
}

// How the cut of a frame splits its draws in two phases against the depth pyramid of the first
// ([[GpuClusterCut]]).
struct ClusterOcclusion
{
    occludes:       bool          // Whether the frame splits its draws.
    history:        bool          // Whether the frame before occluded, in the same view.
    viewProjection: Matrix4x4     // The camera's transform to clip, for row vectors.
    width:          u32           // Pixels of the depth the pyramid reduces.
    height:         u32
    sampler:        u32     // Sampler table entry the pyramid is read with.
    buckets:        u32     // Buckets of the first lists; their second lists follow, then the buckets of the shadow views.
}

// The buffers of the cut of one frame slot.
struct ClusterCutFrame
{
    views:            BufferHandle
    viewsDescriptor:  Descriptor
    viewData:         [..] u32       = []     // The mapped views, then the bucket table.
    output:           BufferHandle
    outputDescriptor: Descriptor
    outputCapacity:   u64     // Words.
    used:             u64     // Words of the cut buffer the cut of the current frame fills; the instances culled beside it follow ([[GpuClusterCut.reserveTail]]).
    readback:         BufferHandle
    readbackData:     [..] const u32 = []
    readbackCapacity: u64                               // Words.
    feedbackViews:    u32                               // Views of the last frame recorded in the slot.
    feedbackCasters:  u32                               // Words of the feedback of its seeded casters, after the wanted indices of the views.
    feedbackDemand:   u32                               // Words of the demand of that frame, after them.
    demandRevision:   u64                               // Revision of the tables whose clusters that demand counts.
    pending:          Array!{ClusterGateEntry}          // What that frame decides from its wanted indices.
    casters:          Array!{ClusterCasterFeedback}     // The gated primitives of that frame, casters then camera views, in the order of their feedback.
    casterPoolWords:  u64                               // The words of the value pool of the seeded casters of that frame,
    poolWords:        u64                               // of the value pool of the camera's seeded views,
    seedCapacity:     u64                               // and the seeds the instance culling of that frame could append,
    gatedPool:        u64                               // then the words of that pool and those seeds the gated views could take,
    gatedSeeds:       u64
    casterPoolFull:   u64     // then what the casters' pool and the gated ones would have been with room for every instance slot of every seeded view.
    poolFull:         u64
    seedsFull:        u64
    retainsShadows:   bool     // Whether some shadow views of that frame were not drawn: its casters do not measure the rooms of a whole frame.
}

// A view of a frame that decides, once its wanted indices are read back, whether its instance
// keeps its classic level: its draw and the indices of the classic level within the same error.
struct ClusterGateEntry
{
    key:   ClusterGateKey
    limit: u64
}

// What decides between the clusters and the classic level of a draw the CPU queues
// ([[GpuCulling.gate]]): the draw, and for a caster the stable key of its shadow view
// ([[ShadowView.key]]), zero for the camera. The key of a page of a virtual shadow map names its
// light, level and page, so that a decision follows the page whatever its index among the views.
struct ClusterGateKey
{
    draw: u64     // [[DrawItem.id]].
    view: u64
}

// A gated primitive of a frame, as its feedback is read back: the primitive, the room of each of
// its cluster buckets in a view that frame gave it, and whether its feedback is that of its camera
// views rather than of its casters.
struct ClusterCasterFeedback
{
    primitive: u32
    room:      u32
    camera:    bool
    stamp:     u64
    resident:  u32
    paged:     bool
}

// A primitive whose casters the cut of a frame seeds in its shadow views
// ([[Renderer.prepareClusterDraws]]).
struct ClusterSeedCaster
{
    mesh:         u32
    primitive:    u32
    pipeline:     u32     // Its paged shadow pipeline, which draws its clusters,
    classic:      u32     // and its shadow pipeline, which draws its classic levels.
    slots:        u64     // Instance slots that place it.
    room:         u32     // Draws each of its cluster buckets holds in a view.
    classicFirst: u32     // Its first bucket in the classic run of a view.
    run:          u32     // First caster of the shared paged depth run.
    drawRoom:     u32     // Combined capacity at that first caster, zero elsewhere.
}

// Pipelines for a primitive's camera passes.
struct CameraPipelines
{
    depth:      u32 = PipelineCache.Missing
    shading:    u32 = PipelineCache.Missing
    gbuffer:    u32 = PipelineCache.Missing
    visibility: u32 = PipelineCache.Missing
    resolve:    u32 = PipelineCache.Missing     // The resolve of the visibility buffer that shades it instead of the forward pass, once ready.
}

// A seeded primitive whose camera views decide in the frame between its clusters and its classic
// level ([[Renderer.cameraGateOf]]): the instance slots that place it unmirrored and mirrored, the
// pipelines that draw its classic levels for each, and the draws each of its cluster buckets holds
// for those views.
struct ClusterCameraGate
{
    primitive: u32
    ready:     bool
    slots:     [2] u64
    pipelines: [2] CameraPipelines
    room:      u64
}

// The push constants of `shaders/clustercut.comp`.
struct ClusterCutConstants
{
    tables:          u32
    residency:       u32
    views:           u32
    output:          u32
    viewCount:       u32     // Views, one workgroup each.
    listBase:        u32     // Word of the cut buffer where the drawn list starts.
    listCapacity:    u32
    bucketTable:     u32     // Word of the views where the bucket table starts.
    resetWords:      u32     // Words the reset zeroes.
    meshRecords:     u32     // Word of the cut buffer where the mesh task arguments of the buckets start.
    occlusion:       u32     // One when the draws split in two phases.
    visibility:      u32     // Buffer table entry of the visibility of the views.
    visibilityTable: u32     // Word of the views where the first visibility word of each view starts, then the rows of the camera's transform.
    stamp:           u32     // Of this frame.
    testBase:        u32     // Word of the cut buffer where the clusters listed for the second phase start, two words each.
    testCapacity:    u32
    bucketCount:     u32     // Buckets of the first lists; their second lists follow.
    pyramid:         u32     // Texture table entry of the depth pyramid, set when the second phase records,
    sampler:         u32     // and sampler table entry it is read with.
    levels:          u32     // Levels of the pyramid.
    viewWidth:       u32     // Pixels of the depth it reduces.
    viewHeight:      u32
    pyramidWidth:    u32     // Texels of its first level.
    pyramidHeight:   u32
    cutStamp:        u32     // Marks the groups the traversal visits in this frame; never zero.
    frameTable:      u32     // Word of the views where the frame's camera starts.
    drawTable:       u32     // Buffer table entry of the draw records, for the seeded views.
    seedBase:        u32     // Word of the cut buffer where the work block starts: the counters of the cut, then the seeds.
    seedTable:       u32     // Word of the views where the seeding of each primitive starts.
    seedCapacity:    u32     // Seeds the work block holds; zero without seeding.
    step:            u32     // The [[ClusterCutStep]] of the dispatch, its argument from bit 8.
}

#assert(#sizeof(ClusterCutConstants) <= 128)

impl GpuClusterCut
{
    // Words of the cut buffer before the wanted indices of each view.
    const HeaderWords = 12_u32

    // Words of the indexed indirect arguments of one draw.
    const ArgumentWords = 5_u32

    // Words of the arguments of a mesh task draw.
    const MeshTaskWords = 3_u32

    // Words of the visibility of a view before its bits: instance slot, mesh and stamp.
    const VisibilityHeader = 3_u64

    const GroupSize = 64_u32

    // Both dimensions fit the Vulkan minimum. The shader checks the tail.
    private func dispatchEntries(commands: *CommandList, entries: u32)
    {
        const Row = 65535_u32
        let groups = (entries + GroupSize - 1) / GroupSize
        commands.dispatch(Math.min(groups, Row), (groups + Row - 1) / Row)
    }

    // Words of a view per group of its hierarchy: the value, whether the resident cut refines it,
    // the stamp of the frame that visited it, and its place in the visited list.
    const ViewGroupWords = 4_u64

    // Header words of the cut buffer that count the groups the traversal of every view visited,
    // the clusters in view their normal cones left out, the most workgroups a step dispatched,
    // and the frames whose resident cuts needed a workgroup per view.
    const VisitedWord = 2_u64
    const AwayWord    = 3_u64
    const WidestWord  = 4_u64
    const PassesWord  = 5_u64

    // Header words that count the words of the value pool the seeded casters asked for, the seeds
    // the instance culling appended for gated views and the words of the value pool the camera's
    // gated views asked for, room or not, and the views that fell back to a classic level when no
    // seed was available. The high bit records whether any such view cast shadows.
    const CasterPoolWord = 6_u64
    const SeedsWord      = 7_u64
    const CameraPoolWord = 8_u64
    const UnseededWord   = 9_u64
    const ShadowFallback = 0x8000_0000_u32

    // Header words that count the groups left hidden at the end of the frame, whose descent the
    // traversal skipped, and the groups the first phase left hidden that the second descended.
    const HiddenWord  = 10_u64
    const RevivedWord = 11_u64

    // Marks a step of the second phase of occlusion, over the part of the queue it fills, and a
    // step of the descent of the undecided gated views, over its own part.
    const LateStep    = 0x80_u32
    const DescendStep = 0x40_u32

    // Words of the work block that count the hidden groups the descent queued again, the gated
    // views that hid groups and that their bounds decided, and those they left undecided, which
    // descended them (std.prism.135).
    const DescendedWord    = 28_u64
    const BoundDecidedWord = 29_u64
    const UndecidedWord    = 30_u64

    // Words of the work block before the seeds: the counters of the queue, of the seeds and values
    // the gated views asked for, and the arguments of the indirect dispatches of the steps (see
    // `shaders/clustercut.comp`), then the words of a seed: its slot, primitive and view.
    const SeedHeader = 32_u64
    const SeedWords  = 3_u64

    // Words of the work block where the arguments of the indirect dispatches start: of the setup,
    // of a wave, of a dispatch over the whole queue, of a residency pass, and of a workgroup per
    // view.
    const SetupArgs    = 1_u64
    const WaveArgs     = 8_u64
    const QueueArgs    = 11_u64
    const PassArgs     = 14_u64
    const ConvergeArgs = 20_u64

    // Marks a step of one workgroup.
    const OneGroup = Swag.U64.Max

    // Residency passes over the whole queue before the cuts that still remove a group finish with a
    // workgroup per view.
    const ResidencyPasses = 3_u32

    // Words of the record of a view the setup resolves: that of [[ClusterCutView]], then the
    // length of its list of visited groups, its visibility, whether it is valid, then for a seeded
    // caster its gate record, its limit, its wanted indices, the clusters its resident cut draws,
    // its shadow view, its classic level, its texels and its choice, then the bounds of the
    // indices below the groups a gated camera view left hidden, their number, and whether it
    // descends them.
    const ResolvedWords = 76_u64

    // Words of the record of a seeded shadow view ([[ClusterSeedShadow]]).
    const ShadowWords = 28_u64

    // Bits every stamp of a visit carries, which no value or index of the cut buffer does.
    const StampBits = 0xC000_0000_u32

    // Words of the camera in the views ([[ClusterCutCamera]]) and where its fields start, then
    // where the records of the seeded shadow views lie in the views, and the resolved views and
    // the queue in the cut buffer, with the entries the queue holds, then the value pool of the
    // seeded casters, the runs of the camera's gated primitives, and the seeding of each primitive
    // and the bucket table, which the instance culling reads.
    const FrameWords       = 45_u64
    const FrameCosine      = 44_u64
    const FrameRows        = 8_u64
    const FrameLodEye      = 24_u64
    const FramePool        = 29_u64
    const FramePoolWords   = 30_u64
    const FrameSeedBits    = 31_u64
    const FrameSeedSlot    = 32_u64
    const FrameShadows     = 33_u64
    const FrameResolved    = 34_u64
    const FrameQueue       = 35_u64
    const FrameQueueSize   = 36_u64
    const FrameCasterPool  = 37_u64
    const FrameCasterWords = 38_u64
    const FrameCameraRuns  = 39_u64
    const FrameSeedTable   = 40_u64
    const FrameBuckets     = 41_u64
    const FrameGatedSeeds  = 42_u64
    const FrameGatedPool   = 43_u64

    // Returns the readback of the last frame recorded in slot `slot`, whose work is complete: the
    // header, the wanted indices of each of its views, the feedback of the primitives whose casters
    // it seeded ([[ClusterSeedPrimitive.FeedbackWords]]), then the demand of each cluster of every mesh of the tables, when a view asked for clusters:
    // zero for a cluster no view needs, the largest value of its group across the views that need
    // it otherwise, as the bits of an `f32`.
    mtd feedback(device: IDevice, slot: u32)->[..] const u32 fail
    {
        if slot >= .frames.count or not (.frames[slot].feedbackViews or .frames[slot].feedbackCasters or .frames[slot].feedbackDemand)
        {
            return []
        }

        let frame = ref .frames[slot]
        let words = cast(u64, HeaderWords) + frame.feedbackViews + frame.feedbackCasters + frame.feedbackDemand
        try device.invalidateBuffer(frame.readback, 0, words * #sizeof(u32))
        return frame.readbackData[0 until words]
    }

    // Writes `views` and the buckets `buckets` into the frame slot `slot`, whose work is complete,
    // places the values of their groups, the drawn list and the draws of each bucket in its cut
    // buffer, and sets the constants of the dispatch. A bucket gives its capacity; the call fills
    // the rest.
    //
    // With `occlusion.occludes`, the first `occlusion.buckets` buckets are those of the first
    // lists, then as many for their second lists, in the same order, then those of the shadow
    // views, which do not occlude.
    //
    // Each bucket holds, after the instance slot of each draw, the distance its caster moves away
    // from the light, which the shadow views read ([[ShadowClusterBucket]]).
    //
    // With `seeding`, the instance culling of the frame appends seeds to the cut buffer before the
    // cut ([[ClusterSeeding]]): the cut then resolves a view per seed after the views, and the
    // seeded views draw into the buckets their primitive and shadow view name. `camera` is the
    // frame's.
    mtd prepare(device: IDevice, tables: *ClusterCutTables, slot: u32, views: [..] const ClusterCutView, buckets: [..] ClusterCutBucket, occlusion: ClusterOcclusion = {}, seeding: ClusterSeeding = {}, camera: ClusterCutCamera = {}) fail
    {
        if .frames.count <= slot
        {
            .frames.resize(slot + 1)
        }

        // The views, the bucket table, the visibility of each view, the camera, the seeding of each
        // primitive, then the seeded shadow views.
        let frame       = ref .frames[slot]
        let seeds       = seeding.primitives.count != 0
        let viewWords   = views.count * (#sizeof(ClusterCutView) / #sizeof(u32))
        let tableWords  = viewWords + buckets.count * 4
        let frameWords  = tableWords + views.count
        let seedTable   = frameWords + FrameWords
        let shadowTable = seedTable + seeding.primitives.count * (#sizeof(ClusterSeedPrimitive) / #sizeof(u32))
        let gateTable   = shadowTable + seeding.shadows.count * ShadowWords
        let inputWords  = gateTable + seeding.gates.count
        if frame.viewData.count < inputWords
        {
            frame.releaseViews(device)
            let capacity = GpuCullBuffer.grownWords(device, inputWords)
            frame.views = try device.createBuffer(BufferDesc{size: capacity * #sizeof(u32), usage: .Storage, memory: .Upload}, [])
            frame.viewsDescriptor = try device.createBufferDescriptor(frame.views, 0, 0)
            var bytes = try device.mapBuffer(frame.views)
            frame.viewData = Swag.makeSlice(cast([*] u32, bytes.buffer), capacity)
        }

        // The demand of the clusters of every mesh follows the wanted indices, when a view asks
        // for clusters, then the counts of the buckets and the arguments of their mesh task
        // draws; the reset zeroes them all.
        var asks = seeds
        for view in views where (view.flags & ClusterCutView.Resident) and not (view.flags & ClusterCutView.Measure)
        {
            asks = true
            break
        }

        var demands = 0_u64
        var bases: Array!{u32}
        if asks
        {
            for mesh in tables.meshes
            {
                bases.add(cast(u32, demands))
                demands += mesh.clusterCount
            }
        }

        // The wanted indices of each view, then the feedback of the seeded casters, then the
        // demand, the bucket counts, their mesh task arguments, and the room the seeded casters
        // reserved in each run.
        let gated    = cast(u64, HeaderWords) + views.count
        let wanted   = gated + seeding.feedbackWords
        let counts   = wanted + demands
        let meshes   = counts + buckets.count
        let runs     = meshes + buckets.count * MeshTaskWords
        var refine   = runs + seeding.runs + seeding.cameraRuns
        var pairs    = 0_u64
        var groups   = 0_u64
        var resident = seeds
        let records  = Swag.makeSlice(cast([*] ClusterCutView, frame.viewData.buffer), views.count)
        for view, index in views
        {
            let mesh = tables.meshes[view.mesh]
            records[index]        = view
            records[index].refine = cast(u32, refine)
            records[index].demand = ClusterCutView.NoDemand
            if demands and
               (view.flags & ClusterCutView.Resident) and
               not (view.flags & ClusterCutView.Measure)
            {
                records[index].demand = cast(u32, wanted + bases[view.mesh])
            }

            refine += cast(u64, mesh.groupCount) * ViewGroupWords
            groups += mesh.groupCount
            if not (view.flags & (ClusterCutView.Draw | ClusterCutView.Measure))
            {
                pairs += mesh.clusterCount
            }

            resident = resident or (view.flags & ClusterCutView.Resident) != 0
        }

        // The work block, its seeds and the values of the seeded views follow those of the views,
        // which the reset zeroes; the traversal reads no value of a seeded view it has not
        // written. Then the record of each view the setup resolves, and the queue, which holds
        // every group of every view once, and when the traversal hides groups, every group of the
        // camera's seeded views a second time, for those the second phase descends again.
        let resetWords = refine
        let seedBase   = refine
        let pool       = seedBase + SeedHeader + seeding.seeds * SeedWords
        let casterPool = pool + seeding.poolWords
        let resolved   = casterPool + seeding.casterPoolWords
        let queue      = resolved + (views.count + seeding.seeds) * ResolvedWords
        let hides      = occlusion.occludes and seeds and .groupOcclusion
        let revisits   = hides ? seeding.poolWords / ViewGroupWords : 0
        let queueSize  = groups + (seeding.poolWords + seeding.casterPoolWords) / ViewGroupWords + revisits
        let listBase   = queue + queueSize * 2
        var words      = listBase + pairs * 2

        // The clusters in view of the views that draw, listed for the second phase, and the
        // visibility of each such view, then that of the seeded views, the same words for each
        // instance slot.
        let testBase   = words
        var tests      = 0_u64
        var visibility = 0_u64
        var seedBits   = 0_u64
        if occlusion.occludes
        {
            for view, index in views
            {
                var offset = 0_u64
                if (view.flags & ClusterCutView.Draw) and not (view.flags & ClusterCutView.Shadow)
                {
                    let count = cast(u64, tables.meshes[view.mesh].clusterCount)
                    offset     = visibility
                    visibility += VisibilityHeader + (count + 31) / 32
                    tests      += count
                }

                frame.viewData[tableWords + index] = cast(u32, offset)
            }

            seedBits   = visibility
            visibility += seeding.slots * seeding.slotWords
            tests      += seeding.tests
            words      += tests * 2
            try .reserveVisibility(device, visibility)
            .stamp += occlusion.history ? 1 : 2
        }

        for ref bucket, index in buckets
        {
            bucket.count      = cast(u32, counts + index)
            bucket.meshRecord = cast(u32, meshes + index * MeshTaskWords)
            bucket.commands   = cast(u32, words)
            bucket.slots      = cast(u32, words + cast(u64, bucket.capacity) * ArgumentWords)
            words             += cast(u64, bucket.capacity) * (ArgumentWords + 2)
            let at = viewWords + index * 4
            frame.viewData[at]     = bucket.count
            frame.viewData[at + 1] = bucket.commands
            frame.viewData[at + 2] = bucket.slots
            frame.viewData[at + 3] = bucket.capacity
        }

        // The camera, then the seeding of each primitive with the demand of its mesh.
        let block = frame.viewData[frameWords until seedTable]
        for ref word in block
        {
            deref word = 0
        }

        let cameraWords: [8] f32 = [camera.eye.x, camera.eye.y, camera.eye.z, 0, camera.direction.x, camera.direction.y, camera.direction.z, 0]
        for value, index in cameraWords
        {
            block[index] = cast #bit (u32, value)
        }

        block[3] = camera.perspective ? 1 : 0
        for row in 4
        {
            for column in 4
            {
                block[FrameRows + row * 4 + column] = cast #bit (u32, camera.viewProjection.m[row, column])
            }
        }

        let measure: [5] f32 = [camera.lodEye.x, camera.lodEye.y, camera.lodEye.z, camera.pixels, camera.error]
        for value, index in measure
        {
            block[FrameLodEye + index] = cast #bit (u32, value)
        }

        block[FrameCosine]      = cast #bit (u32, clusterLodDepth(camera.viewProjection).w)
        block[FramePool]        = cast(u32, pool)
        block[FramePoolWords]   = cast(u32, seeding.poolWords)
        block[FrameSeedBits]    = cast(u32, seedBits)
        block[FrameSeedSlot]    = seeding.slotWords
        block[FrameShadows]     = cast(u32, shadowTable)
        block[FrameResolved]    = cast(u32, resolved)
        block[FrameQueue]       = cast(u32, queue)
        block[FrameQueueSize]   = cast(u32, queueSize)
        block[FrameCasterPool]  = cast(u32, casterPool)
        block[FrameCasterWords] = cast(u32, seeding.casterPoolWords)
        block[FrameCameraRuns]  = cast(u32, runs + seeding.runs)
        block[FrameSeedTable]   = cast(u32, seedTable)
        block[FrameBuckets]     = cast(u32, viewWords)
        block[FrameGatedSeeds]  = cast(u32, seeding.gatedSeeds)
        block[FrameGatedPool]   = cast(u32, seeding.gatedPool)

        let seeded = Swag.makeSlice(cast([*] ClusterSeedPrimitive, frame.viewData.buffer + seedTable), seeding.primitives.count)
        let gates  = frame.viewData[gateTable until inputWords]
        for word, index in seeding.gates
        {
            gates[index] = word
        }

        // A gate record names its feedback among the feedback words; the cut writes it in the
        // cut buffer.
        for primitive, index in seeding.primitives
        {
            seeded[index] = primitive
            if primitive.mesh != ClusterSeedPrimitive.NoMesh
            {
                seeded[index].demand = cast(u32, wanted + bases[primitive.mesh])
            }

            if primitive.gate != ClusterSeedPrimitive.NoBucket
            {
                seeded[index].gate = cast(u32, gateTable + primitive.gate)
                gates[primitive.gate + ClusterSeedPrimitive.GateFeedback] += cast(u32, gated)
            }

            if primitive.camera != ClusterSeedPrimitive.NoBucket
            {
                seeded[index].camera = cast(u32, gateTable + primitive.camera)
                gates[primitive.camera + ClusterSeedPrimitive.GateFeedback] += cast(u32, gated)
            }
        }

        // The seeded shadow views, as the cut measures their casters.
        for shadow, index in seeding.shadows
        {
            let record = frame.viewData[shadowTable + index * ShadowWords until shadowTable + (index + 1) * ShadowWords]
            for row in 4
            {
                for column in 4
                {
                    record[row * 4 + column] = cast #bit (u32, shadow.viewProjection.m[row, column])
                }
            }

            let measure: [6] f32 = [shadow.depth.x, shadow.depth.y, shadow.depth.z, shadow.depth.w, shadow.pixels, shadow.error]
            for value, at in measure
            {
                record[16 + at] = cast #bit (u32, value)
            }

            record[22] = shadow.bucket
            record[23] = shadow.classic
            record[24] = cast(u32, runs) + shadow.runs
            record[25] = cast #bit (u32, shadow.classicError)
            record[26] = shadow.levelBit
        }

        // A buffer created anew holds no stamp of this frame only once its values are zeroed.
        var fresh = false
        if frame.outputCapacity < words
        {
            frame.releaseOutput(device)
            let capacity = GpuCullBuffer.grownWords(device, words)
            frame.output           = try device.createBuffer(BufferDesc{size: capacity * #sizeof(u32), usage: .Storage | .Indirect | .CopySource}, [])
            frame.outputDescriptor = try device.createBufferDescriptor(frame.output, 0, 0)
            frame.outputCapacity   = capacity
            fresh                  = true
        }

        if frame.readbackCapacity < counts
        {
            frame.releaseReadback(device)
            let capacity = Math.max(counts + counts / 2, 256)
            frame.readback = try device.createBuffer(BufferDesc{size: capacity * #sizeof(u32), usage: .CopyDest, memory: .Readback}, [])
            let bytes = try device.mapBuffer(frame.readback)
            frame.readbackData     = Swag.makeSlice(cast([*] const u32, bytes.buffer), capacity)
            frame.readbackCapacity = capacity
        }

        try device.flushBuffer(frame.views, 0, inputWords * #sizeof(u32))
        try tables.preparePipelines(device)
        .frameCount           += 1
        frame.used            = words
        .pipelines            = tables.pipelines
        .current              = slot
        .seeded               = seeds
        .levels               = tables.levels
        .resident             = resident
        .gates                = seeding.feedbackWords != 0
        .hides                = hides
        frame.feedbackViews   = cast(u32, views.count)
        frame.feedbackCasters = cast(u32, seeding.feedbackWords)
        frame.feedbackDemand  = cast(u32, demands)
        frame.casterPoolWords = seeding.casterPoolWords
        frame.poolWords       = seeding.poolWords
        frame.seedCapacity    = seeds ? seeding.seeds : 0
        frame.gatedPool       = seeding.gatedPool
        frame.gatedSeeds      = seeds ? seeding.gatedSeeds : 0
        frame.casterPoolFull  = seeding.casterPoolFull
        frame.poolFull        = seeding.poolFull
        frame.seedsFull       = seeding.seedsFull
        frame.demandRevision  = tables.revision
        .constants            = {tables: tables.tables.descriptor.index,
                                 residency: tables.residency.descriptor.index,
                                 views: frame.viewsDescriptor.index,
                                 output: frame.outputDescriptor.index,
                                 viewCount: cast(u32, views.count),
                                 listBase: cast(u32, listBase),
                                 listCapacity: cast(u32, pairs),
                                 bucketTable: cast(u32, viewWords),
                                 resetWords: cast(u32, fresh ? listBase : resetWords),
                                 meshRecords: cast(u32, meshes),
                                 visibilityTable: cast(u32, tableWords),
                                 cutStamp: StampBits | (.frameCount & ~StampBits),
                                 frameTable: cast(u32, frameWords),
                                 drawTable: seeding.drawTable,
                                 seedBase: cast(u32, seedBase),
                                 seedTable: cast(u32, seedTable),
                                 seedCapacity: seeds ? cast(u32, seeding.seeds) : 0}
        if occlusion.occludes
        {
            let layout = HzbLayout.of(occlusion.width, occlusion.height)
            with ref .constants
            {
                .occlusion     = me.hides ? 3 : 1
                .visibility    = me.visibilityDescriptor.index
                .stamp         = me.stamp
                .testBase      = cast(u32, testBase)
                .testCapacity  = cast(u32, tests)
                .bucketCount   = occlusion.buckets
                .sampler       = occlusion.sampler
                .levels        = layout.levels
                .viewWidth     = occlusion.width
                .viewHeight    = occlusion.height
                .pyramidWidth  = layout.width
                .pyramidHeight = layout.height
            }
        }
    }

    // Makes the cut buffer of the current frame, once prepared, hold `words` more words after
    // those of the cut, where the frame culls its instances beside the cut ([[GpuCulling]]), and
    // returns the word where they start. A buffer that grows is created anew: the frame fills it
    // whole.
    mtd reserveTail(device: IDevice, words: u64)->u64 fail
    {
        let frame = ref .frames[.current]
        let base  = frame.used
        if frame.outputCapacity < base + words
        {
            frame.releaseOutput(device)
            let capacity = GpuCullBuffer.grownWords(device, base + words)
            frame.output           = try device.createBuffer(BufferDesc{size: capacity * #sizeof(u32), usage: .Storage | .Indirect | .CopySource}, [])
            frame.outputDescriptor = try device.createBufferDescriptor(frame.output, 0, 0)
            frame.outputCapacity   = capacity
            .constants.output      = frame.outputDescriptor.index
            .constants.resetWords  = .constants.listBase
        }

        return base
    }

    // Makes the visibility of the views hold at least `words` words. Words created anew hold
    // nothing a view relies on: a header they happen to match only changes what the first phase
    // draws. A cut none of whose views keeps a word still gets a buffer, which the frame declares
    // to its graph: the first frames of a streamed scene occlude before any cluster is drawn.
    mtd reserveVisibility(device: IDevice, words: u64) fail
    {
        if .visibility.isValid() and .visibilityCapacity >= words
        {
            return
        }

        .releaseVisibility(device)
        let capacity = GpuCullBuffer.grownWords(device, words)
        .visibility           = try device.createBuffer(BufferDesc{size: capacity * #sizeof(u32), usage: .Storage}, [])
        .visibilityDescriptor = try device.createBufferDescriptor(.visibility, 0, 0)
        .visibilityCapacity   = capacity
    }

    mtd releaseVisibility(device: IDevice)
    {
        if .visibility.isValid()
        {
            device.destroyDescriptor(.visibilityDescriptor)
            device.destroyBuffer(.visibility)
        }

        .visibility           = {}
        .visibilityDescriptor = {}
        .visibilityCapacity   = 0
    }

    // Records the second phase of the current frame, with the cut buffer and the visibility in the
    // `ShaderWrite` state: when the traversal hides groups, the test of their reach against the
    // depth pyramid of texture table entry `pyramid` and the descent of those that show, then the
    // copy of the wanted indices and the demand to the readback buffer of the slot again; then the
    // test of the clusters the cut listed against the pyramid.
    mtd const recordOcclusion(commands: *CommandList, pyramid: u32)
        where ends commands.barrierData
        where ends commands.commands
    {
        if not .constants.viewCount and not .seeded
        {
            return
        }

        var constants = .constants
        constants.pyramid = pyramid
        if .hides
        {
            .recordHidden(commands, constants)
        }

        if not constants.testCapacity
        {
            return
        }

        .barrierSteps(commands)
        commands.setPipeline(.pipelines[2])
        commands.setPushConstants(constants)
        dispatchEntries(commands, constants.testCapacity)
    }

    // Records the part of the second phase that tests the groups the traversal could leave hidden
    // and descends those that show, as [[recordTraversal]] does over its own part of the queue,
    // with `constants`, which name the pyramid.
    mtd const recordHidden(commands: *CommandList, constants: ClusterCutConstants)
        where ends commands.barrierData
        where ends commands.commands
    {
        let frame = ref .frames[.current]
        commands.setPipeline(.pipelines[1])
        .recordLateStep(commands, constants, .Phase, 0, OneGroup)
        .recordLateStep(commands, constants, .Test, 0, QueueArgs)
        for .levels
        {
            .recordLateStep(commands, constants, .WaveArgs, 0, OneGroup)
            .recordLateStep(commands, constants, .Expand, 0, WaveArgs)
        }

        .recordLateStep(commands, constants, .PhaseArgs, 0, OneGroup)
        for level in .levels
        {
            .recordLateStep(commands, constants, .Raise, level, QueueArgs)
        }

        .recordLateStep(commands, constants, .Resident, 0, QueueArgs)
        if .resident
        {
            for pass in ResidencyPasses
            {
                .recordLateStep(commands, constants, .PassArgs, pass == 0 ? 1 : 0, OneGroup)
                .recordLateStep(commands, constants, .Remove, 0, PassArgs)
            }

            .recordLateStep(commands, constants, .ViewArgs, 0, OneGroup)
            .recordLateStep(commands, constants, .Converge, 0, ConvergeArgs)
        }

        .recordLateStep(commands, constants, .Clear, 0, QueueArgs)
        .recordLateStep(commands, constants, .Emit, 0, QueueArgs)
        commands.barrier(Barrier.ofBuffer(frame.output, .ShaderWrite, .CopySource))
        commands.copyBuffer(frame.output, 0, frame.readback, 0, (cast(u64, HeaderWords) + frame.feedbackViews + frame.feedbackCasters + frame.feedbackDemand) * #sizeof(u32))
        commands.barrier(Barrier.ofBuffer(frame.output, .CopySource, .ShaderWrite))
    }

    // Records step `step` of the second phase with argument `argument`, from `constants`, as
    // [[recordStep]] records a step of the first; the visibility the steps before wrote is visible
    // too.
    mtd const recordLateStep(commands: *CommandList, constants: ClusterCutConstants, step: ClusterCutStep, argument: u32, arguments: u64)
        where ends commands.barrierData
        where ends commands.commands
    {
        .barrierSteps(commands)
        var stepped = constants
        stepped.step = cast(u32, step) | LateStep | (argument << 8)
        .dispatchStep(commands, stepped, arguments)
    }

    // Makes what the steps before wrote to the cut buffer and the visibility visible to the next.
    mtd const barrierSteps(commands: *CommandList)
        where ends commands.barrierData
        where ends commands.commands
    {
        for buffer in [.frames[.current].output, .visibility]
        {
            var barrier = Barrier.ofBuffer(buffer, .ShaderWrite, .ShaderWrite)
            barrier.beforeStages = .Compute
            barrier.afterStages  = .Compute
            commands.barrier(barrier)
        }
    }

    // Records the cut of the current frame, its cut buffer in the `ShaderWrite` state: the reset of
    // its counters, the steps of the cut, then the copy of the wanted indices and the demand to the
    // readback buffer of the slot. The cut buffer is left in the `ShaderWrite` state.
    // A frame whose instance culling seeds views records the reset before it and the rest after it
    // ([[recordReset]], [[recordTraversal]]).
    mtd const record(commands: *CommandList)
        where ends commands.barrierData
        where ends commands.commands
    {
        .recordReset(commands)
        var barrier = Barrier.ofBuffer(.output(), .ShaderWrite, .ShaderWrite)
        barrier.beforeStages = .Compute
        barrier.afterStages  = .Compute
        commands.barrier(barrier)
        .recordTraversal(commands)
    }

    // Records the reset of the counters of the current frame and of its work block.
    mtd const recordReset(commands: *CommandList)
        where ends commands.commands
    {
        if not .constants.viewCount and not .seeded
        {
            return
        }

        let words = Math.max(.constants.resetWords, .constants.seedBase + cast(u32, SeedHeader))
        commands.setPipeline(.pipelines[0])
        commands.setPushConstants(.constants)
        dispatchEntries(commands, words)
    }

    // Records the cut of the current frame once its counters are reset and its seeds appended: the
    // setup of every view, a wave per level of the hierarchies, the raise of the values level by
    // level, the residency passes, and the clusters each cut draws, each step an indirect dispatch
    // over the queue the steps before filled ([[ClusterCutStep]]); then the copy of the wanted
    // indices and the demand to the readback buffer of the slot.
    mtd const recordTraversal(commands: *CommandList)
        where ends commands.barrierData
        where ends commands.commands
    {
        if not .constants.viewCount and not .seeded
        {
            return
        }

        let frame = ref .frames[.current]
        commands.setPipeline(.pipelines[1])
        .recordStep(commands, .Setup, 0, SetupArgs)
        for .levels
        {
            .recordStep(commands, .WaveArgs, 0, OneGroup)
            .recordStep(commands, .Expand, 0, WaveArgs)
        }

        .recordStep(commands, .QueueArgs, 0, OneGroup)
        for level in .levels
        {
            .recordStep(commands, .Raise, level, QueueArgs)
        }

        .recordStep(commands, .Resident, 0, QueueArgs)
        if .resident
        {
            for pass in ResidencyPasses
            {
                .recordStep(commands, .PassArgs, pass == 0 ? 1 : 0, OneGroup)
                .recordStep(commands, .Remove, 0, PassArgs)
            }

            .recordStep(commands, .ViewArgs, 0, OneGroup)
            .recordStep(commands, .Converge, 0, ConvergeArgs)
        }

        .recordStep(commands, .Emit, 0, QueueArgs)
        if .gates
        {
            .recordStep(commands, .Gate, 0, SetupArgs)
            if .hides
            {
                .recordDescent(commands)
            }

            .recordStep(commands, .GatedEmit, 0, QueueArgs)
        }

        // The gated emit reads the visibility bits of the frame before, which the clear then
        // gives way to the second phase's.
        if .constants.occlusion
        {
            .recordStep(commands, .Clear, 0, QueueArgs)
        }

        commands.barrier(Barrier.ofBuffer(frame.output, .ShaderWrite, .CopySource))
        commands.copyBuffer(frame.output, 0, frame.readback, 0, (cast(u64, HeaderWords) + frame.feedbackViews + frame.feedbackCasters + frame.feedbackDemand) * #sizeof(u32))
        commands.barrier(Barrier.ofBuffer(frame.output, .CopySource, .ShaderWrite))
    }

    // Records the descent of the gated camera views whose hidden groups leave their choice
    // undecided (std.prism.135), as [[recordTraversal]] records the cut over its own part of the
    // queue: their hidden groups queued again, a wave per level, the raise, the residency passes
    // and the count of what each cut draws; then the gate decides them from their whole cut, and
    // the dispatches over the queue cover all of it again.
    mtd const recordDescent(commands: *CommandList)
        where ends commands.barrierData
        where ends commands.commands
    {
        .recordStep(commands, .Descend, 0, OneGroup, DescendStep)
        .recordStep(commands, .Requeue, 0, QueueArgs, DescendStep)
        for .levels
        {
            .recordStep(commands, .WaveArgs, 0, OneGroup, DescendStep)
            .recordStep(commands, .Expand, 0, WaveArgs, DescendStep)
        }

        .recordStep(commands, .DescendArgs, 0, OneGroup, DescendStep)
        for level in .levels
        {
            .recordStep(commands, .Raise, level, QueueArgs, DescendStep)
        }

        .recordStep(commands, .Resident, 0, QueueArgs, DescendStep)
        if .resident
        {
            for pass in ResidencyPasses
            {
                .recordStep(commands, .PassArgs, pass == 0 ? 1 : 0, OneGroup, DescendStep)
                .recordStep(commands, .Remove, 0, PassArgs, DescendStep)
            }

            .recordStep(commands, .ViewArgs, 0, OneGroup, DescendStep)
            .recordStep(commands, .Converge, 0, ConvergeArgs, DescendStep)
        }

        .recordStep(commands, .Emit, 0, QueueArgs, DescendStep)
        .recordStep(commands, .Gate, 1, SetupArgs)
        .recordStep(commands, .QueueArgs, 0, OneGroup)
    }

    // Records step `step` of the cut with argument `argument`, once what the steps before wrote is
    // visible: one workgroup with `OneGroup`, an indirect dispatch whose arguments lie at word
    // `arguments` of the work block otherwise. `marks` marks a step of the descent.
    mtd const recordStep(commands: *CommandList, step: ClusterCutStep, argument: u32, arguments: u64, marks = 0_u32)
        where ends commands.barrierData
        where ends commands.commands
    {
        let output  = .frames[.current].output
        var barrier = Barrier.ofBuffer(output, .ShaderWrite, .ShaderWrite)
        barrier.beforeStages = .Compute
        barrier.afterStages  = .Compute
        commands.barrier(barrier)

        var constants = .constants
        constants.step = cast(u32, step) | marks | (argument << 8)
        .dispatchStep(commands, constants, arguments)
    }

    // Dispatches a step with `constants`: one workgroup with `OneGroup`, an indirect dispatch
    // whose arguments lie at word `arguments` of the work block otherwise.
    mtd const dispatchStep(commands: *CommandList, constants: ClusterCutConstants, arguments: u64)
        where ends commands.barrierData
        where ends commands.commands
    {
        commands.setPushConstants(constants)
        if arguments == OneGroup
        {
            commands.dispatch(1)
            return
        }

        let output = .frames[.current].output
        commands.barrier(Barrier.ofBuffer(output, .ShaderWrite, .IndirectArgument))
        commands.dispatchIndirect(output, (cast(u64, constants.seedBase) + arguments) * #sizeof(u32))
        commands.barrier(Barrier.ofBuffer(output, .IndirectArgument, .ShaderWrite))
    }

    // Returns the cut buffer of the current frame.
    mtd const output()->BufferHandle => .frames.count ? .frames[.current].output : {}

    // Returns the word of the cut buffer of the current frame where the values of the groups of its
    // view `view` start; whether its resident cut refines each group follows them.
    mtd const refineOf(view: u64)->u32
    {
        let views = cast([*] const ClusterCutView, .frames[.current].viewData.buffer)
        return views[view].refine
    }

    mtd release(device: IDevice)
        where ends .frames
    {
        for ref frame in .frames
        {
            frame.releaseViews(device)
            frame.releaseOutput(device)
            frame.releaseReadback(device)
        }

        .frames.clear()
        .pipelines[0] = {}
        .pipelines[1] = {}
        .pipelines[2] = {}
        .constants    = {}
        .releaseVisibility(device)
    }
}

impl ClusterCutFrame
{
    mtd releaseViews(device: IDevice)
    {
        if .views.isValid()
        {
            device.destroyDescriptor(.viewsDescriptor)
            device.destroyBuffer(.views)
        }

        .views           = {}
        .viewsDescriptor = {}
        .viewData        = []
    }

    mtd releaseOutput(device: IDevice)
    {
        if .output.isValid()
        {
            device.destroyDescriptor(.outputDescriptor)
            device.destroyBuffer(.output)
        }

        .output           = {}
        .outputDescriptor = {}
        .outputCapacity   = 0
    }

    mtd releaseReadback(device: IDevice)
    {
        device.destroyBuffer(.readback)
        .readback         = {}
        .readbackData     = []
        .readbackCapacity = 0
        .feedbackViews    = 0
        .feedbackCasters  = 0
        .feedbackDemand   = 0
    }
}

// A camera draw of a dense primitive whose cut the GPU makes this frame.
struct ClusterCutItem
{
    item:     DrawItem
    mirrored: bool
    limit:    u64     // Indices of the classic level within the same error, two thirds of them.
    shadow:   u32 = NoShadow     // The shadow view whose caster it is, `NoShadow` for the camera,
    pipeline: u32 = PipelineCache.Missing     // with the caster's shadow pipeline,
    viewKey:  u64     // and the stable key of that view ([[ShadowView.key]]).
}

impl ClusterCutItem
{
    // Marks the camera's draws.
    const NoShadow = Swag.U32.Max

    // Returns the key of the decision between the clusters and the classic level of the draw
    // ([[GpuCulling.gate]]): its identifier, with the stable key of its shadow view for a caster.
    mtd const gateKey()->ClusterGateKey => {.item.id(), .shadow == NoShadow ? 0 : .viewKey}
}

// The casters of a shadow view drawn from a bucket of the GPU cut ([[Renderer.queueShadowClusterCut]]):
// one indexed indirect draw with a count, from the pool chunk `chunk`, with the shadow pipeline
// of the primitive. After the instance slot of each draw, the bucket holds the distance its
// caster moves away from the light, the error of the cluster's level in world units. A bucket of
// the classic level `level` holds the seeded casters that draw that level instead of their
// clusters ([[ClusterSeeding]]), each one draw of its indices with the primitive's shadow pipeline.
struct ShadowClusterBucket
{
    pageBin:      u32 = NoLevel     // Word of its compact draw list within a page slot, when binned.
    view:         u32     // The shadow view.
    primitive:    u32
    pipeline:     u32     // Its shadow pipeline.
    chunk:        u32
    position:     u32               // Word of the cut buffer where the instance slots of its draws start.
    arguments:    u32               // Word of their indexed arguments.
    count:        u32               // Word of the count of its draws,
    capacity:     u32               // and the most draws it holds.
    meshRecord:   u32 = 0           // Word of the arguments of its mesh task draw.
    meshPipeline: u32 = PipelineCache.Missing     // In `Renderer.meshPipelines`, when its clusters draw through the mesh stages,
    meshBuffers:  [3] u32           // with the storage entry of the words of the chunk, then two unused words.
    level:        u32 = NoLevel     // Entry of `Renderer.meshLevels` a bucket of a classic level draws, `NoLevel` for clusters.
}

// The pass that cuts the hierarchies of the frame on the GPU ([[GpuClusterCut]]), before the
// passes that draw the clusters it selects. A frame whose instance culling seeds views records it
// in two passes around the instance culling: the reset of the cut buffer, then the traversal.
struct ClusterCutPass
{
    cut:        maybe *const GpuClusterCut
    output:     GraphResource     // The cut buffer, imported.
    visibility: GraphResource     // The visibility of the views, imported, with occlusion.
    readback:   GraphResource     // The feedback buffer, also written by the late traversal when it revisits hidden groups.
    stage:      ClusterCutStage
}

enum ClusterCutStage
{
    Whole         // The reset, then the traversal.
    Reset         // The reset alone, before the instance culling seeds views.
    Traversal     // The traversal alone, once the views are seeded.
}

// The second phase of the occlusion of the cut ([[GpuClusterCut.recordOcclusion]]), once the depth
// pyramid of the first phase is built.
struct ClusterOcclusionPass
{
    cut:     maybe *const GpuClusterCut
    pyramid: GraphResource
}

impl IRenderPass for ClusterOcclusionPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        if let cut = .cut
        {
            cut.recordOcclusion(commands, graph.textureDescriptor(.pyramid).index)
        }
    }
}

impl IRenderPass for ClusterCutPass
{
    mtd impl record(_: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        if let cut = .cut
        {
            switch .stage
            {
            case .Whole:     cut.record(commands)
            case .Reset:     cut.recordReset(commands)
            case .Traversal: cut.recordTraversal(commands)
            }
        }
    }
}

// The camera's cluster draws cut and drawn on the GPU (std.prism.012).
//
// With [[Prism.RenderSettings.gpuCulling]] while meshes stream, the pages of the cluster
// hierarchies go to a page pool ([[ClusterPagePool]]) and the renderer keeps the tables of every
// hierarchy and the residency of its pages on the GPU ([[ClusterCutTables]]). Each frame, the camera
// draws of dense primitives that are not deformed queue a view of their instance instead of
// cutting on the CPU; a compute pass cuts every view as [[MeshClusterDag.cut]] does with the
// resident pages, and appends the clusters each draws to the indirect draws of the bucket of its
// primitive, mirroring and pool chunk. The opaque passes draw each bucket with one indexed
// indirect draw with a count.
//
// The CPU keeps the classic level of an instance whose wanted cut draws more than two thirds of
// the indices of the classic level within the same error. The GPU counts those indices, and the
// CPU reads them back once the frame slot completes: the decision of a frame comes from an earlier
// frame of the same view, and an instance not yet measured draws clusters. An instance that keeps
// its classic level is still measured each frame. When the instance culling seeds the views
// (std.prism.098), the GPU decides in the frame instead, for the camera's instances as for the
// shadow casters, and draws the classic level from buckets of the cut ([[ClusterSeedPrimitive]]).
//
// The clusters a view that draws needs to stream come from the GPU too: the cut raises each
// cluster [[MeshClusterDag.demand]] lists to the value of its group, across the views, and the CPU
// adds what it reads back to the plan that follows ([[MeshStreaming.cutClusters]]) instead of
// measuring those draws, a few frames late. Draws the cut only measures, deformed instances and
// casters the GPU does not seed are still measured, and cut, on the CPU
// ([[GpuCulling.cpuClusterDraws]]).
impl Renderer
{
    // Reports whether the pages of cluster hierarchies go to the page pool, which the GPU's cut
    // draws from: once a frame has cut on the GPU, until the scene changes.
    mtd const poolsClusterPages()->bool => .poolClusterPages and .clusterCutFeatures()

    // Reports whether the device can cut cluster hierarchies and draw their clusters.
    mtd const clusterCutFeatures()->bool
    {
        let features = .device.features()
        return features.compute and
               features.indirect and
               features.indirectCount and
               features.storageBuffers and
               features.maxPushConstantBytes >= #sizeof(ClusterCutConstants)
    }

    // Brings the tables of the hierarchies and the residency of their pages up to date on the GPU,
    // and reports whether the GPU can cut them this frame.
    mtd refreshClusterResidency()->bool fail
    {
        let streaming = .meshStreaming
        if not streaming or not .poolsClusterPages()
        {
            return false
        }

        let tables = ref .clusterTables
        if tables.revision != streaming.clusterRevision or tables.meshes.count != streaming.meshes.count
        {
            var dags: Array!{*const MeshClusterDag}
            for ref mesh in streaming.meshes
            {
                dags.add(ref mesh.clusters)
            }

            try tables.build(.device, dags.toSlice())
            tables.revision        = streaming.clusterRevision
            .clusterResidencyDirty = true
        }

        // A resident cluster draws from its chunk of the pool, at the corner address of its page there.
        if .clusterResidencyDirty
        {
            var placements: Array!{ClusterPlacement}
            for ref mesh, number in streaming.meshes where not mesh.clusters.isEmpty()
            {
                let dag = ref mesh.clusters
                placements.clear()
                placements.resize(dag.clusters.count)
                for cluster, index in dag.clusters
                {
                    if cluster.resident and cluster.place.chunk != ClusterPagePool.NoChunk
                    {
                        placements[index] = {cluster.place.corner(), cluster.place.chunk}
                    }
                }

                discard tables.setResidency(cast(u32, number), dag, placements.toSlice())
            }

            .clusterResidencyDirty = false
        }

        try tables.upload(.device)
        return true
    }

    // Marks the revisions of the culling lists with the seeded primitives.
    const SeedRevisionBit = 1_u64 << 63

    // Marks a seeded primitive among the draws whose clusters the cut asks for
    // ([[GpuCulling.demanding]]), apart from the identifiers of the draws.
    const SeedDemand = 1_u64 << 63

    // Decides into `set` which primitives the instance culling seeds the cut's views of
    // (std.prism.098): the streamed primitives whose hierarchy the GPU can cut and draw, as
    // [[queueClusterCut]] decides for one draw, with every child of their root in the page pool.
    // The camera's CPU culling of a frame that reads the set leaves out their undeformed instances
    // ([[cullFilter]]), and no CPU code runs for them in the frame: the instance culling appends a
    // seed for each instance it keeps, and the cut builds its view. A set equal to `same` takes its
    // revision, so that the CPU culling keeps its slots when frames read one set, then the other.
    //
    // It reads the residency of the hierarchies, which only the streaming of a frame changes: it
    // runs once a frame has drawn, before the next one streams, or on the calling thread when no
    // frame is in flight ([[renderFrame]]).
    mtd refreshClusterSeeds(set: *ClusterSeedSet, same: maybe *const ClusterSeedSet, settings: *const RenderSettings)
        where .seedsBefore.primitives keeps set
        where set.primitives keeps me
        where ends .seedsBefore.primitives
        where ends set.meshes
        where ends set.primitives
        where ends set.seeds
    {
        // A renderer that cuts nothing on the GPU seeds nothing, and keeps a set that says so.
        let streaming = .meshStreaming
        let seeds     = settings.gpuCulling and streaming and streaming.hasClusters and .poolsClusterPages()
        if not seeds and set.built and not set.count and set.source == .cullRevision
        {
            return
        }

        // The set the frame read may be the one it decides: its lists are kept aside to compare.
        var before: maybe *const ClusterSeedSet = same
        if same and cast(*const void, same) == cast(*const void, set)
        {
            swap(ref .seedsBefore.primitives, ref set.primitives)
            .seedsBefore.built    = set.built
            .seedsBefore.source   = set.source
            .seedsBefore.revision = set.revision
            before = ref .seedsBefore
        }

        let count = .cullPrimitives.count
        set.seeds.resize(count)
        set.count = 0
        for primitive in count
        {
            let seeded = seeds and .seedsClusterCut(cast(u32, primitive))
            set.seeds[primitive] = seeded
            if seeded
            {
                set.count += 1
            }
        }

        set.source = .cullRevision
        set.built  = true
        set.primitives.clear()
        for eligible, primitive in .cullPrimitives
        {
            set.primitives.add(eligible or set.seeds[primitive])
        }

        // A mesh mounted since the culling lists were built has primitives past them: none is drawn.
        set.meshes.clear()
        for mesh in Math.max(.meshFirst.count, 1) - 1
        {
            var every = true
            for primitive in .meshFirst[mesh] until .meshFirst[mesh + 1] where primitive >= set.primitives.count or not set.primitives[primitive]
            {
                every = false
                break
            }

            set.meshes.add(every)
        }

        // The revisions of the merged lists never meet those of the instance culling alone.
        if before and
           before.built and
           before.source == set.source and
           before.primitives.count == set.primitives.count
        {
            var equal = true
            for eligible, primitive in set.primitives where eligible != before.primitives[primitive]
            {
                equal = false
                break
            }

            if equal
            {
                set.revision = before.revision
                return
            }
        }

        .seedCullRevision = ((.seedCullRevision + 1) & ~SeedRevisionBit) | SeedRevisionBit
        set.revision      = .seedCullRevision
    }

    // Reports whether the instance culling may seed the cut's views of `primitive`: a streamed
    // opaque primitive whose hierarchy is read and whose root the GPU can refine.
    mtd const seedsClusterCut(primitive: u32)->bool
    {
        let streaming = unwrap .meshStreaming
        if primitive >= streaming.byPrimitive.count or streaming.byPrimitive[primitive] == MeshStreaming.NotStreamed
        {
            return false
        }

        let streamed = ref streaming.meshes[streaming.byPrimitive[primitive]]
        if streamed.clusters.isEmpty() or
           streamed.levels.isEmpty() or
           not streamed.pack or
           streamed.clustersFailed or
           streamed.priority <= 0 or
           .materials[.primitives[primitive].material].transparent
        {
            return false
        }

        let dag = ref streamed.clusters
        if dag.groups[dag.root()].poolBytes + streamed.levels.back().bytes > .meshMemoryBudget
        {
            return false
        }

        for cluster in dag.childrenOf(dag.root()) where not cluster.resident or cluster.place.chunk == ClusterPagePool.NoChunk
        {
            return false
        }

        return true
    }

    // Restore classic draws excluded by the seed filter if the root or any required paged
    // camera pass is unavailable. The cut may still measure that primitive for streaming.
    mtd restoreSeedDraws(world: *const RenderWorld, frame: *const CameraFrame, published: bool) fail
        where ends .drawItems
    {
        if not .meshStreaming or not frame.clusterSeeds or not frame.clusterSeeds.count
        {
            return
        }

        let seeds  = frame.clusterSeeds.seeds.toSlice()
        let counts = .drawTable().meshCounts.toSlice()
        var skips: [2] Array!{bool}
        for mesh in .meshFirst.count - 1
        {
            for primitive in .meshFirst[mesh] until .meshFirst[mesh + 1] where primitive < seeds.count and
                                                                               seeds[primitive] and
                                                                               not .cullPrimitives[primitive] and
                                                                               .primitives[primitive].indexCount
            {
                var restore = 3_u8
                if published and .seedsClusterCut(primitive)
                {
                    restore = 0
                    if .deferredPipelines
                    {
                        let gpu = ref .primitives[primitive]
                        for mirror in 2
                        {
                            let at = mesh * 2 + mirror
                            if at < counts.count and
                               counts[at] and
                               not try .pagedCameraReady(gpu, mirror != 0, false, false, frame.screenSpace)
                            {
                                restore |= 1_u8 << mirror
                            }
                        }
                    }

                    if restore
                    {
                        if .gpuCulling.classicCameraPages.isEmpty()
                        {
                            .gpuCulling.classicCameraPages.resize(.primitives.count)
                        }

                        .gpuCulling.classicCameraPages[primitive] = restore
                    }
                }

                for ref skip, mirror in skips where restore & (1_u8 << mirror)
                {
                    if skip.isEmpty()
                    {
                        skip.resize(.primitives.count)
                        skip.fill(true)
                    }

                    skip[primitive] = false
                }
            }
        }

        if skips[0].isEmpty() and skips[1].isEmpty()
        {
            return
        }

        for slot in world.slotCount() where not world.isDeformed(slot) and world.cellFades[slot] == 0
        {
            let skip = ref skips[world.mirrored[slot] ? 1 : 0]
            if not skip.isEmpty()
            {
                world.cullSlot(frame.planes, slot, ref .drawItems, skip.toSlice())
            }
        }
    }

    // Queues the cut of streamed primitive `meshIndex`, drawn by `item`, for the GPU, as
    // [[measureMeshClusters]] draws it, and reports whether the instance draws clusters; false
    // draws its classic level. The undeformed instances of the primitives the instance culling
    // seeds never come here ([[refreshClusterSeeds]]): this is the path of the other instances,
    // and of every instance when the frame does not cull on the GPU.
    mtd queueClusterCut(world: *const RenderWorld, item: DrawItem, viewProjection: Matrix4x4, meshIndex: u32, scale: f32)->bool
    {
        .gpuCulling.cpuClusterDraws += 1
        let streaming = unwrap .meshStreaming
        let streamed  = ref streaming.meshes[meshIndex]
        if streamed.clusters.isEmpty() or
           not streamed.pack or
           streamed.clustersFailed or
           streamed.priority <= 0 or
           .materials[.primitives[item.primitive].material].transparent
        {
            return false
        }

        let transform = world.transforms[item.instance]
        let view      = MeshClusterView{frustum: Frustum3.fromMatrix(transform.multiplied(viewProjection)),
                                        transform: transform,
                                        depth: clusterLodDepth(viewProjection),
                                        eye: .lodEye,
                                        pixels: .lodPixels,
                                        scale: largestScale(transform),
                                        error: streaming.levelError,
                                        resident: true}

        var classic = streamed.levels.count - 1
        while classic and (view.error == 0 or streamed.levels[classic].error * scale > view.error)
        {
            classic -= 1
        }

        let dag = ref streamed.clusters
        if dag.groups[dag.root()].poolBytes + streamed.levels.back().bytes > .meshMemoryBudget or
           not .clusterTables.isResident(meshIndex, dag.root())
        {
            return false
        }

        let culling = ref .gpuCulling
        var draws   = true
        if let found = culling.gate.tryFind(ClusterGateKey{item.id(), 0})
        {
            draws = found.value
        }

        var cut = ClusterCutView.of(view, meshIndex)
        cut.flags |= draws ? ClusterCutView.Draw : ClusterCutView.Measure
        cut.slot  = item.instance
        if draws and
           not world.singular[item.instance] and
           not ShaderKey{.primitives[item.primitive].key}.has(ShaderKey.DoubleSidedBit)
        {
            cut.flags |= ClusterCutView.Cone
        }

        culling.clusterViews.add(cut)
        culling.clusterItems.add({item, world.mirrored[item.instance], cast(u64, streamed.levels[classic].indexCount) * 2 / 3})
        return draws
    }

    // Queues the cut of the casters of a dense primitive drawn by `item` in shadow view `index`,
    // `view`, with shadow pipeline `pipeline`, for the GPU's cut of the frame, as
    // [[shadowMeshClusters]] cuts them on the CPU: measured in texels of the view with the error of
    // [[Prism.Renderer.setMeshShadowLevelError]], as far as the resident clusters allow. Returns
    // whether the GPU draws them; false when the primitive has no hierarchy to cut, when its root
    // is not resident, or when the GPU found the classic level within the same error cheaper in an
    // earlier frame of the same view and caster, the view being known by its stable key
    // ([[ShadowView.key]]): the caster then draws a classic level.
    //
    // The casters of the primitives the instance culling seeds never come here in a frame that
    // culls its shadow views on the GPU: the cut decides for them in the frame ([[ClusterSeeding]]).
    mtd queueShadowClusterCut(world: *const RenderWorld, view: *const ShadowView, index: u64, item: DrawItem, pipeline: u32)->bool
    {
        .gpuCulling.cpuClusterDraws += 1
        let streaming = .meshStreaming
        if not streaming or
           not streaming.hasClusters or
           not .gpuCulling.cutsOnGpu or
           item.primitive >= streaming.byPrimitive.count
        {
            return false
        }

        let meshIndex = streaming.byPrimitive[item.primitive]
        if meshIndex == MeshStreaming.NotStreamed or world.isDeformed(item.instance)
        {
            return false
        }

        let streamed = ref streaming.meshes[meshIndex]
        let gpu      = ref .primitives[item.primitive]
        if streamed.clusters.isEmpty() or
           streamed.levels.isEmpty() or
           (gpu.indexCount and gpu.levelCount != streamed.levels.count) or
           not streamed.pack or
           streamed.clustersFailed or
           streamed.priority <= 0 or
           .materials[.primitives[item.primitive].material].transparent
        {
            return false
        }

        let transform = world.transforms[item.instance]
        let texels    = shadowTexels(view)
        let cut       = MeshClusterView{frustum: Frustum3.fromMatrix(transform.multiplied(view.viewProjection)),
                                        transform: transform,
                                        depth: texels.depth,
                                        shadow: true,
                                        pixels: texels.pixels,
                                        scale: largestScale(transform),
                                        error: .clusterShadowError(view),
                                        resident: true}

        // The classic level within the same error, as [[wantedMeshClusters]] picks it.
        let scale   = .shadowMeasure(world, view, item.instance, item.primitive).texels
        var classic = streamed.levels.count - 1
        while classic and (cut.error == 0 or streamed.levels[classic].error * scale > cut.error)
        {
            classic -= 1
        }

        let dag = ref streamed.clusters
        if dag.groups[dag.root()].poolBytes + streamed.levels.back().bytes > .meshMemoryBudget or
           not .clusterTables.isResident(meshIndex, dag.root())
        {
            return false
        }

        let entry   = ClusterCutItem{item, false, cast(u64, streamed.levels[classic].indexCount) * 2 / 3, cast(u32, index), pipeline, view.key}
        let culling = ref .gpuCulling
        var draws   = true
        if let found = culling.gate.tryFind(entry.gateKey())
        {
            draws = found.value
        }

        var record = ClusterCutView.of(cut, meshIndex)
        record.flags |= draws ? ClusterCutView.Draw : ClusterCutView.Measure
        record.slot  = item.instance
        culling.clusterViews.add(record)
        culling.clusterItems.add(entry)
        return draws
    }

    // Returns the buckets of the GPU cut of the current frame that draw casters of shadow view
    // `view`, none when the frame does not cut its casters on the GPU.
    mtd const shadowClustersOf(view: u64)->[..] const ShadowClusterBucket
    {
        let buckets = .gpuCulling.shadowBuckets.toSlice()
        var first   = 0_u64
        while first < buckets.count and buckets[first].view != view
        {
            first += 1
        }

        var end = first
        while end < buckets.count and buckets[end].view == view
        {
            end += 1
        }

        return buckets[first until end]
    }

    // Returns how the camera's views of seeded primitive `primitive`, of mesh `mesh`, decide in the
    // frame between its clusters and its classic level (std.prism.098): not ready when the
    // primitive's classic levels are not those of its stream or none is resident, or when the
    // classic pipelines are not ready for a mirroring that `table` places it with.
    // [[restoreSeedDraws]] already checked the paged camera passes for these primitives.
    //
    // In a frame drawn through the visibility buffer, a classic bucket enters the buffer as a CPU
    // draw of a level does: the visibility pass names each of its instances, and the forward pass
    // shades them over the buffer's depth, since the resolve fetches no triangle of a level.
    mtd cameraGateOf(table: *const DrawTable, mesh, primitive: u32, screenSpace: bool)->ClusterCameraGate fail
    {
        var result: #returntype
        let streaming = unwrap .meshStreaming
        let gpu       = ref .primitives[primitive]
        let streamed  = ref streaming.meshes[streaming.byPrimitive[primitive]]
        if not gpu.levelCount or
           gpu.levelResident >= gpu.levelCount or
           gpu.levelCount != streamed.levels.count
        {
            return result
        }

        for mirrored in 2
        {
            let at = cast(u64, mesh) * 2 + mirrored
            result.slots[mirrored] = at < table.meshCounts.count ? table.meshCounts[at] : 0
            if not result.slots[mirrored]
            {
                continue
            }

            var pipelines = try .cameraPipelines(gpu, mirrored == 1, false, false, screenSpace, paged: false)
            if not try .cameraPipelinesReady(pipelines)
            {
                return {}
            }

            // The forward pass shades the level until its visibility resolve is ready.
            if pipelines.visibility != PipelineCache.Missing
            {
                let resolve = try .pipelineFor(gpu, .VisibilityResolve, mirrored == 1, false)
                if try .materialPipelineReady(resolve, ref .pipelines, optional: true)
                {
                    pipelines.resolve = resolve
                }
            }

            result.pipelines[mirrored] = pipelines
        }

        let clusters = cast(u64, .clusterTables.meshes[streaming.byPrimitive[primitive]].clusterCount)
        result.primitive = primitive
        result.room      = .gpuCulling.cameraRoomOf(primitive, (result.slots[0] + result.slots[1]) * clusters)
        result.ready     = true
        return result
    }

    // Appends to `words` the gate record of primitive `primitive` ([[ClusterSeedPrimitive.GateWords]]):
    // its first classic bucket in a view's classic run `classicFirst`, its feedback `feedback`
    // among the feedback of the frame's gated primitives, the room `room` of each of its cluster
    // buckets in a view, its place `ordinal` among the primitives of its runs, the local box of the
    // primitive in `world`, and its classic levels.
    mtd const addGateRecord(world: *const RenderWorld, words: *Array!{u32}, primitive, classicFirst, feedback, room, ordinal: u32)
        where ends words
    {
        let streaming = unwrap .meshStreaming
        let gpu       = ref .primitives[primitive]
        let levels    = streaming.meshes[streaming.byPrimitive[primitive]].levels.toSlice()
        let box       = world.primitiveBoxes[primitive]
        words.add(cast(u32, levels.count))
        words.add(gpu.levelResident)
        words.add(classicFirst)
        words.add(feedback * cast(u32, ClusterSeedPrimitive.FeedbackWords))
        words.add(room)
        words.add(ordinal)
        for value in [box.center.x, box.center.y, box.center.z, box.extent.x, box.extent.y, box.extent.z]
        {
            words.add(cast #bit (u32, value))
        }

        // The error and indices the gate measures, then what the classic level draws.
        for level, number in levels
        {
            let drawn = ref .meshLevels[gpu.levelFirst + number]
            words.add(cast #bit (u32, level.error))
            words.add(level.indexCount)
            words.add(drawn.indexCount)
            words.add(drawn.firstIndex)
        }
    }

    // Decides from the wanted indices the frame slot `slot` read back which instances keep their
    // classic level, sorts the queued views into the buckets of their primitive, mirroring and
    // pool chunk, and prepares the cut of the frame of the slot. Leaves no bucket without a view.
    //
    // With occlusion ([[occludesFor]]), the cut splits the draws of the camera `frame` in two
    // phases ([[ClusterOcclusion]]); `history` tells whether the frame before occluded.
    //
    // When the frame seeds the cut's views from its instance culling ([[refreshClusterSeeds]]), each
    // seeded primitive takes a run of buckets per mirroring that `world` places it with, with room
    // for every cluster of each such instance, and no view of it is queued.
    //
    // The casters of the seeded primitives are seeded too in each shadow view the GPU culls, and
    // the cut decides for each in the frame between its clusters and its classic level, as
    // [[shadowMeshClusters]] decides: each such view takes a run of cluster buckets per primitive,
    // whose room comes from what earlier frames asked for ([[GpuCulling.casterRooms]]), and a
    // classic bucket per classic level of each primitive, with room for each instance that places
    // it. A caster whose clusters find no room draws its classic level; the frame that reads it
    // back grows the room and draws the pages of the virtual shadow maps again.
    //
    // The camera's seeded instances of a primitive whose classic levels are those of its stream
    // decide the same way ([[cameraGateOf]]), through the visibility buffer too: their run of
    // cluster buckets per mirroring holds what earlier frames asked for
    // ([[GpuCulling.cameraRooms]]), and a classic bucket per resident classic level holds each
    // instance that places it. The seeds and the camera's values of the gated views hold the share
    // of them earlier frames asked for ([[GpuCulling.seedRoom]], [[GpuCulling.cameraPool]]); an
    // instance short of them draws a classic level rather than going missing. Those of a seeded
    // primitive that is not gated follow, with room for every instance that places it.
    mtd prepareClusterDraws(world: *const RenderWorld, frame: *const CameraFrame, slot: u32, screenSpace: bool, history: bool) fail
    {
        let culling = ref .gpuCulling
        let cut     = ref culling.cut
        let words   = try cut.feedback(.device, slot)
        if slot < cut.frames.count
        {
            let last    = ref cut.frames[slot]
            let pending = ref last.pending
            let casters = GpuClusterCut.HeaderWords + pending.count
            let demand  = casters + last.feedbackCasters
            if words.count == demand + last.feedbackDemand
            {
                cut.visited    = words[GpuClusterCut.VisitedWord]
                cut.facingAway = words[GpuClusterCut.AwayWord]
                cut.widest     = words[GpuClusterCut.WidestWord]
                cut.viewPasses = words[GpuClusterCut.PassesWord]
                for entry, index in pending
                {
                    culling.gate.add(entry.key, words[GpuClusterCut.HeaderWords + index] <= entry.limit)
                }

                .readSeedFeedback(last, words[0 until GpuClusterCut.HeaderWords], words[casters until demand])
                if last.feedbackDemand and last.demandRevision == .clusterTables.revision
                {
                    .readClusterDemand(words[demand until words.count])
                }
            }

            pending.clear()
            last.casters.clear()
            last.feedbackViews   = 0
            last.feedbackCasters = 0
            last.feedbackDemand  = 0
        }

        culling.clusters    = false
        culling.cutDeclared = false
        culling.seeded      = false
        culling.shadowBuckets.clear()
        culling.demanding.clear()
        culling.seeds.clear()
        defer
        {
            culling.clusterViews.clear()
            culling.clusterItems.clear()
        }

        if not culling.cutsOnGpu
        {
            return
        }

        // A primitive of the frame's seeds whose root left the pool since they were decided keeps
        // its seeds, which the cut then drops ([[ClusterSeedPrimitive.NoMesh]]).
        let table = .drawTable()
        var seedFlags: [..] const bool = []
        if let seedSet = frame.clusterSeeds where seedSet.count
        {
            seedFlags = seedSet.seeds.toSlice()
        }

        let seeding = seedFlags.count == .primitives.count and
                      seedFlags.count and
                      table.cullRecords.count == world.slotCount()
        if culling.clusterViews.isEmpty() and not seeding
        {
            return
        }

        // One run of buckets for each primitive and mirroring, a bucket for each chunk of the
        // pool, each with room for every cluster of the views of the run.
        let chunks = cast(u32, .clusterPages.chunks.count)
        var runs:       HashTable!{u64, u32}
        var firsts:     Array!{u32}
        var capacities: Array!{u32}
        var heads:      Array!{ClusterCutItem}
        for entry, index in culling.clusterItems where entry.shadow == ClusterCutItem.NoShadow
        {
            let key   = cast(u64, entry.item.primitive) * 2 + (entry.mirrored ? 1 : 0)
            let found = runs.tryFind(key)
            var run   = cast(u32, firsts.count)
            if found
            {
                run = found.value
            }
            else
            {
                runs.add(key, run)
                firsts.add(ClusterPagePool.NoChunk)
                capacities.add(0)
                heads.add(entry)
            }

            capacities[run] += .clusterTables.meshes[culling.clusterViews[index].mesh].clusterCount
            culling.clusterViews[index].bucket = run
        }

        // The camera's views of a seeded primitive decide in the frame between its clusters and
        // its classic level, as its casters do, when both can draw for every mirroring that places
        // it ([[cameraGateOf]]). Their clusters then share a room measured from earlier frames
        // ([[GpuCulling.cameraRooms]]); without a gate, they have room for every cluster.
        let streaming = unwrap .meshStreaming
        var cameraGates: Array!{ClusterCameraGate}
        var gateOf:      HashTable!{u32, u32}
        if seeding and culling.cut.cameraGates
        {
            for mesh in .meshFirst.count - 1
            {
                for primitive in .meshFirst[mesh] until .meshFirst[mesh + 1] where primitive < seedFlags.count and seedFlags[primitive] and .seedsClusterCut(primitive)
                {
                    if culling.keepsClassicCamera(primitive, 3)
                    {
                        continue
                    }

                    let gate = try .cameraGateOf(table, cast(u32, mesh), primitive, screenSpace)
                    if gate.ready
                    {
                        gateOf.add(primitive, cast(u32, cameraGates.count))
                        cameraGates.add(gate)
                    }
                }
            }
        }

        // Each seeded primitive and mirroring has room for every cluster of each instance that
        // places it so, or for its measured room when it is gated.
        if seeding
        {
            for mesh in .meshFirst.count - 1
            {
                for primitive in .meshFirst[mesh] until .meshFirst[mesh + 1] where primitive < seedFlags.count and seedFlags[primitive] and .seedsClusterCut(primitive)
                {
                    let clusters = .clusterTables.meshes[streaming.byPrimitive[primitive]].clusterCount
                    let gated    = gateOf.tryFind(primitive)
                    for mirrored in 2
                    {
                        let at    = cast(u64, mesh) * 2 + mirrored
                        let slots = cast(u64, at < table.meshCounts.count ? table.meshCounts[at] : 0)
                        if not slots
                        {
                            continue
                        }

                        let key   = cast(u64, primitive) * 2 + mirrored
                        let found = runs.tryFind(key)
                        var run   = cast(u32, firsts.count)
                        if found
                        {
                            run = found.value
                        }
                        else
                        {
                            runs.add(key, run)
                            firsts.add(ClusterPagePool.NoChunk)
                            capacities.add(0)
                            heads.add({item: {primitive: primitive}, mirrored: mirrored == 1})
                        }

                        let every = slots * clusters
                        capacities[run] += cast(u32, gated ? Math.min(every, cameraGates[gated.value].room) : every)
                    }
                }
            }
        }

        let taskCapacity = meshTaskCapacity(.device)
        var buckets: Array!{ClusterCutBucket}
        for head, run in heads
        {
            if culling.keepsClassicCamera(head.item.primitive, head.mirrored ? 2 : 1)
            {
                continue
            }

            let gpu       = ref .primitives[head.item.primitive]
            let pipelines = try .cameraPipelines(gpu, head.mirrored, false, false, screenSpace, paged: true)
            if not try .cameraPipelinesReady(pipelines, optional: gpu.indexCount != 0)
            {
                continue
            }

            let shading    = pipelines.shading
            let depth      = pipelines.depth
            let gbuffer    = pipelines.gbuffer
            let visibility = pipelines.visibility

            // The resolve shades the clusters of a chunk, whose pages it decodes from its storage
            // entry.
            let candidate = visibility != PipelineCache.Missing ? try .pipelineFor(gpu, .VisibilityResolve, head.mirrored, false) : PipelineCache.Missing

            var resolve = PipelineCache.Missing
            if candidate != PipelineCache.Missing and try .materialPipelineReady(candidate, ref .pipelines, optional: true)
            {
                resolve = candidate
            }

            // With mesh shaders, every pass of the camera draws the bucket through the task and
            // mesh stages, which read the cut's draws.
            var meshDepth, meshShading, meshGBuffer, meshVisibility = PipelineCache.Missing
            if .meshFrame and capacities[run] <= taskCapacity
            {
                let stages = try .cameraMeshPipelines(depth, shading, gbuffer, visibility)
                meshDepth      = stages.depth
                meshShading    = stages.shading
                meshGBuffer    = stages.gbuffer
                meshVisibility = stages.visibility
            }

            firsts[run] = cast(u32, buckets.count)
            for chunk in chunks
            {
                let valid = .clusterPages.chunks[chunk].words.isValid()
                buckets.add({capacity: valid ? capacities[run] : 0})
                if valid
                {
                    let storage  = .clusterPages.chunks[chunk].storage
                    let resolved = resolve != PipelineCache.Missing and storage.isValid() ? resolve : PipelineCache.Missing
                    let meshBuffers: [3] u32 = [storage.index, 0, 0]

                    culling.buckets.add(CullBucket{primitive: head.item.primitive, depth: depth, shading: shading, gbuffer: gbuffer, chunk: chunk,
                                                   visibility: visibility, resolve: resolved,
                                                   meshDepth: meshDepth, meshShading: meshShading, meshGBuffer: meshGBuffer,
                                                   meshVisibility: meshVisibility, meshBuffers: meshBuffers})
                }
            }
        }

        // Then the classic levels of the gated primitives: a bucket for each level and mirroring,
        // with room for each instance that places the primitive so, drawn with its pipelines of
        // the camera as a CPU draw of the level is ([[ClusterSeeding]]).
        var classicFirsts: HashTable!{u64, u32}
        for gate in cameraGates
        {
            let gpu = ref .primitives[gate.primitive]
            for mirrored in 2 where gate.slots[mirrored]
            {
                let pipelines = gate.pipelines[mirrored]
                classicFirsts.add(cast(u64, gate.primitive) * 2 + mirrored, cast(u32, buckets.count))
                for level in gpu.levelCount
                {
                    let entry    = gpu.levelFirst + level
                    let resident = level >= gpu.levelResident and .meshLevels[entry].indices.isValid()
                    buckets.add({capacity: resident ? cast(u32, gate.slots[mirrored]) : 0})
                    if resident
                    {
                        let resolve = pipelines.resolve != PipelineCache.Missing and .visibilityStorage(gpu, entry) ? pipelines.resolve : PipelineCache.Missing
                        culling.buckets.add(CullBucket{primitive: gate.primitive, depth: pipelines.depth, shading: pipelines.shading, gbuffer: pipelines.gbuffer,
                                                       visibility: pipelines.visibility, resolve: resolve, level: entry})
                    }
                }
            }
        }

        // A pending bucket measures demand while its conventional draw can supply coverage.
        for ref view, index in culling.clusterViews where culling.clusterItems[index].shadow == ClusterCutItem.NoShadow
        {
            let first = firsts[view.bucket]
            if first == ClusterPagePool.NoChunk
            {
                view.flags  = (view.flags & ~ClusterCutView.Draw) | ClusterCutView.Measure
                view.bucket = 0
            }
            else
            {
                view.bucket = first
            }
        }

        // With occlusion, the second lists of the buckets follow the first ones, of the same
        // capacities.
        let occludes = .occludesFor(screenSpace)
        let first    = buckets.count
        var occlusion: ClusterOcclusion
        if occludes
        {
            for index in first
            {
                buckets.add({capacity: buckets[index].capacity})
            }

            try .prepareInstanceCullPipelines(true)
            occlusion = {occludes: true, history: history, viewProjection: frame.viewProjection,
                         width: frame.width, height: frame.height, sampler: .clampEntry.index, buckets: cast(u32, first)}
        }

        // Then a run of buckets for each shadow view and primitive, a bucket for each chunk,
        // drawn with the caster's shadow pipeline. The casters are queued view by view, so the
        // buckets of a view lie together.
        let shadowFirst = buckets.count
        var cameraRuns:   HashTable!{u64, u32}
        var cameraFirsts: Array!{u32}
        swap(ref cameraRuns, ref runs)
        swap(ref cameraFirsts, ref firsts)
        capacities.clear()
        heads.clear()
        for entry, index in culling.clusterItems where entry.shadow != ClusterCutItem.NoShadow
        {
            let key   = (cast(u64, entry.shadow) << 32) | entry.item.primitive
            let found = runs.tryFind(key)
            var run   = cast(u32, firsts.count)
            if found
            {
                run = found.value
            }
            else
            {
                runs.add(key, run)
                firsts.add(cast(u32, buckets.count + cast(u64, run) * chunks))
                capacities.add(0)
                heads.add(entry)
            }

            capacities[run] += .clusterTables.meshes[culling.clusterViews[index].mesh].clusterCount
            culling.clusterViews[index].bucket = run
        }

        for run in heads.count
        {
            for chunk in chunks
            {
                let valid = .clusterPages.chunks[chunk].words.isValid()
                buckets.add({capacity: valid ? capacities[run] : 0})
            }
        }

        for ref view, index in culling.clusterViews where culling.clusterItems[index].shadow != ClusterCutItem.NoShadow
        {
            view.bucket = firsts[view.bucket]
        }

        // The casters of the seeded primitives in the shadow views the GPU culls are seeded too
        // ([[prepareShadowCulledDraws]]). Each such view takes a run of cluster buckets for each
        // such primitive, a bucket for each chunk, drawn with the primitive's paged shadow
        // pipeline, with the room earlier frames asked for ([[GpuCulling.casterRooms]]); then a
        // run of classic buckets, a bucket for each classic level of each primitive, with room for
        // each instance that places the primitive, drawn with its shadow pipeline.
        let shadowCache     = .activeView.isValid() ? ref .viewState.shadowPipelines : ref .pipelines
        let shadowSeedFirst = buckets.count
        var shadowViews:   Array!{u64}
        var shadowCasters: Array!{ClusterSeedCaster}
        var classicLevels   = 0_u32
        if seeding
        {
            let shadowCulling = ref .viewState.shadowCulling
            let ordinals      = .numberShadowViews(world, .viewPreparation.shadowViews)
            if ordinals
            {
                shadowViews.resize(ordinals)
                for ordinal, index in shadowCulling.ordinals where ordinal != ShadowCulling.NoView
                {
                    shadowViews[ordinal] = index
                }

                for mesh in .meshFirst.count - 1
                {
                    let slots = cast(u64, mesh * 2 + 1 < table.meshCounts.count ? table.meshCounts[mesh * 2] + table.meshCounts[mesh * 2 + 1] : 0)
                    if not slots
                    {
                        continue
                    }

                    for primitive in .meshFirst[mesh] until .meshFirst[mesh + 1] where
                        primitive < shadowCulling.seeds.count and shadowCulling.seeds[primitive].paged != PipelineCache.Missing
                    {
                        let gpu      = ref .primitives[primitive]
                        let admitted = shadowCulling.seeds[primitive]
                        let clusters = cast(u64, .clusterTables.meshes[streaming.byPrimitive[primitive]].clusterCount)
                        shadowCasters.add({mesh: cast(u32, mesh), primitive: primitive,
                                           pipeline: admitted.paged,
                                           classic: admitted.classic,
                                           slots: slots,
                                           room: cast(u32, Math.min(slots * clusters, culling.casterRoomOf(primitive, clusters))),
                                           classicFirst: classicLevels})
                        classicLevels += gpu.levelCount
                    }
                }
            }

            // Opaque depth needs only the chunk and pipeline. The instance, page and
            // depth offset travel with each draw. Keep the per-primitive reservation
            // and feedback separate, including the fallback if a reservation fails.
            var leaders: HashTable!{u32, u32}
            for ref caster, number in shadowCasters
            {
                caster.run      = cast(u32, number)
                caster.drawRoom = caster.room
                if shadowCache.key(caster.pipeline).alphaMode() != .Opaque
                {
                    continue
                }

                if let found = leaders.tryFind(caster.pipeline)
                {
                    let head = ref shadowCasters[found.value]
                    if cast(u64, head.drawRoom) + caster.room <= 8192
                    {
                        head.drawRoom   += caster.room
                        caster.run      = head.run
                        caster.drawRoom = 0
                        continue
                    }
                }

                leaders.add(caster.pipeline, caster.run)
            }

            for shadowViews.count
            {
                for caster in shadowCasters
                {
                    for chunk in chunks
                    {
                        let valid = .clusterPages.chunks[chunk].words.isValid()
                        buckets.add({capacity: valid ? caster.drawRoom : 0})
                    }
                }

                // A classic level drawn from the GPU must be on it.
                for caster in shadowCasters
                {
                    let gpu = ref .primitives[caster.primitive]
                    for level in gpu.levelCount
                    {
                        let resident = level >= gpu.levelResident and .meshLevels[gpu.levelFirst + level].indices.isValid()
                        buckets.add({capacity: resident ? cast(u32, caster.slots) : 0})
                    }
                }
            }
        }

        // The seeding of each primitive, with its buckets, and what its instances may take.
        var seeds:         ClusterSeeding
        var shadowRecords: Array!{ClusterSeedShadow}
        var gateWords:     Array!{u32}
        var feedback:      Array!{ClusterCasterFeedback}
        if seeding
        {
            culling.seeds.resize(.primitives.count)
            var visibility: Array!{u32}
            visibility.resize(.meshFirst.count - 1)
            seeds.slots     = world.slotCount()
            seeds.drawTable = table.buffer.descriptor.index
            var ungatedSeeds, ungatedPool = 0_u64
            for mesh in .meshFirst.count - 1
            {
                for primitive in .meshFirst[mesh] until .meshFirst[mesh + 1] where primitive < seedFlags.count and seedFlags[primitive] and .seedsClusterCut(primitive)
                {
                    let meshIndex = streaming.byPrimitive[primitive]
                    let entry     = .clusterTables.meshes[meshIndex]
                    let record    = ref culling.seeds[primitive]
                    let gated     = gateOf.tryFind(primitive)
                    record.mesh       = meshIndex
                    record.visibility = visibility[mesh]
                    record.flags      = ShaderKey{.primitives[primitive].key}.has(ShaderKey.DoubleSidedBit) ? 0 : ClusterCutView.Cone
                    visibility[mesh]  += cast(u32, GpuClusterCut.VisibilityHeader) + (entry.clusterCount + 31) / 32 + (entry.groupCount + 31) / 32
                    for mirrored in 2
                    {
                        record.buckets[mirrored] = ClusterSeedPrimitive.NoBucket
                        let at    = cast(u64, mesh) * 2 + mirrored
                        let slots = cast(u64, at < table.meshCounts.count ? table.meshCounts[at] : 0)
                        if not slots
                        {
                            continue
                        }

                        let bucket = cameraFirsts[cameraRuns.find(cast(u64, primitive) * 2 + mirrored).value]
                        if bucket != ClusterPagePool.NoChunk
                        {
                            record.buckets[mirrored] = bucket
                        }

                        // The views of a primitive that is not gated have room for every
                        // instance, past the room of the gated ones.
                        let words = slots * cast(u64, entry.groupCount) * GpuClusterCut.ViewGroupWords
                        seeds.tests += slots * cast(u64, entry.clusterCount)
                        if gated
                        {
                            seeds.seeds     += slots
                            seeds.poolWords += words
                        }
                        else
                        {
                            ungatedSeeds += slots
                            ungatedPool  += words
                        }
                    }

                    culling.demanding.add(SeedDemand | primitive, true)
                }

                seeds.slotWords = Math.max(seeds.slotWords, visibility[mesh])
            }

            // A seed per seeded shadow view and instance of each primitive whose casters are
            // seeded, the room of their values, and the measure of each shadow view, as
            // [[shadowMeshClusters]] measures a caster; and the gate of each such primitive, with
            // its box and its classic levels, which its casters decide with.
            var casterPool = 0_u64
            var startPool  = 0_u64
            for caster, index in shadowCasters where shadowViews.count
            {
                let meshIndex = streaming.byPrimitive[caster.primitive]
                let entry     = .clusterTables.meshes[meshIndex]
                let slots     = caster.slots * shadowViews.count
                let record    = ref culling.seeds[caster.primitive]
                record.shadow = caster.run * chunks
                record.gate   = cast(u32, gateWords.count)
                seeds.seeds   += slots
                casterPool    += slots * cast(u64, entry.groupCount) * GpuClusterCut.ViewGroupWords
                startPool     += cast(u64, culling.startCasters) * shadowViews.count * cast(u64, entry.groupCount) * GpuClusterCut.ViewGroupWords

                .addGateRecord(world, ref gateWords, caster.primitive, caster.classicFirst, cast(u32, index), caster.room, cast(u32, index))
                let mesh = ref streaming.meshes[streaming.byPrimitive[caster.primitive]]
                feedback.add({caster.primitive, caster.room, false, mesh.clusters.residency, .primitives[caster.primitive].levelResident, .shadows.virtual.hasLights()})
            }

            if shadowCasters.count and shadowViews.count
            {
                seeds.runs = shadowViews.count * shadowCasters.count
                seeds.casterPoolWords = culling.casterPool.ofShare(casterPool, startPool)
                seeds.casterPoolFull  = casterPool
            }

            // The gate of the camera's views of each gated primitive, after those of the casters,
            // with its classic buckets and a run of cluster buckets per mirroring.
            let casterFeedback = cast(u32, feedback.count)
            for gate, ordinal in cameraGates
            {
                let record = ref culling.seeds[gate.primitive]
                record.camera = cast(u32, gateWords.count)
                for mirrored in 2
                {
                    if let found = classicFirsts.tryFind(cast(u64, gate.primitive) * 2 + mirrored)
                    {
                        record.classic[mirrored] = found.value
                    }
                }

                let room = cast(u32, Math.min(gate.room, cast(u64, Swag.U32.Max - 1)))
                .addGateRecord(world, ref gateWords, gate.primitive, 0, casterFeedback + cast(u32, ordinal), room, cast(u32, ordinal))
                feedback.add({gate.primitive, room, true})
            }

            seeds.cameraRuns    = cameraGates.count * 2
            seeds.feedbackWords = feedback.count * ClusterSeedPrimitive.FeedbackWords

            // The seeds and the camera's values of the gated views, where an instance short of
            // them draws a classic level, are bounded by the share of them earlier frames asked
            // for. Those of a primitive that is not gated follow, with room for every instance:
            // the gated views cannot take them ([[ClusterSeeding.gatedSeeds]]).
            seeds.seedsFull  = seeds.seeds
            seeds.poolFull   = seeds.poolWords
            seeds.gatedSeeds = culling.seedRoom.ofShare(seeds.seeds)
            seeds.gatedPool  = culling.cameraPool.ofShare(seeds.poolWords)
            seeds.seeds      = seeds.gatedSeeds + ungatedSeeds
            seeds.poolWords  = seeds.gatedPool + ungatedPool

            let viewBuckets = shadowCasters.count * cast(u64, chunks) + classicLevels
            for index, ordinal in shadowViews where shadowCasters.count
            {
                let view   = ref .shadows.views[index]
                let texels = shadowTexels(view)
                let first  = shadowSeedFirst + ordinal * viewBuckets
                shadowRecords.add({viewProjection: view.viewProjection, depth: texels.depth, pixels: texels.pixels, error: .clusterShadowError(view),
                                   classicError: .meshShadowError,
                                   levelBit: view.paged ? 1_u32 << cast(u32, (view.key >> 56) & 15) : 0,
                                   bucket: cast(u32, first),
                                   classic: cast(u32, first + shadowCasters.count * cast(u64, chunks)),
                                   runs: cast(u32, ordinal * shadowCasters.count)})
            }

            seeds.primitives = culling.seeds.toSlice()
            seeds.shadows    = shadowRecords.toSlice()
            seeds.gates      = gateWords.toSlice()
        }

        // The frame's camera: its eye and projection for the normal cones, and how the seeded
        // views measure their error, as [[queueClusterCut]] measures a draw.
        let perspective = frame.viewProjection.m[0, 3] != 0 or
                          frame.viewProjection.m[1, 3] != 0 or
                          frame.viewProjection.m[2, 3] != 0
        let inverse = frame.viewProjection.inverted()
        let camera  = ClusterCutCamera{eye: .lodEye,
                                       perspective: perspective,
                                       direction: {inverse.m[2, 0], inverse.m[2, 1], inverse.m[2, 2]},
                                       viewProjection: frame.viewProjection,
                                       lodEye: .lodEye,
                                       pixels: .lodPixels,
                                       error: streaming.levelError}
        try cut.prepare(.device, ref .clusterTables, slot, culling.clusterViews.toSlice(), buckets.toSlice(), occlusion, seeds, camera)
        swap(ref cut.frames[slot].casters, ref feedback)
        cut.frames[slot].retainsShadows = .shadows.retainsViews()

        // The buckets of valid chunks, in order, take the words the preparation gave them, and
        // the identifiers of their draws in the visibility buffer, one per cluster it may hold.
        var next    = 0_u64
        var entries = 0_u64
        for index in first where buckets[index].capacity
        {
            let bucket = buckets[index]
            let drawn  = ref culling.buckets[next]
            drawn.position   = bucket.slots
            drawn.arguments  = bucket.commands
            drawn.count      = bucket.count
            drawn.capacity   = bucket.capacity
            drawn.meshRecord = bucket.meshRecord
            drawn.entry      = cast(u32, entries)
            entries          += bucket.capacity
            if occludes
            {
                let second = buckets[first + index]
                drawn.secondPosition   = second.slots
                drawn.secondArguments  = second.commands
                drawn.secondCount      = second.count
                drawn.secondMeshRecord = second.meshRecord
            }

            next += 1
        }

        // With mesh shaders, the casters' buckets draw through the task and mesh stages, which
        // read the cut's draws as the camera's buckets do.
        culling.shadowBuckets.clear()
        let shadowMeshes = .meshShadowClustersFor(ref .settings)
        for head, run in heads
        {
            var meshPipeline = PipelineCache.Missing
            if shadowMeshes and capacities[run] <= taskCapacity
            {
                meshPipeline = try .meshPipelineOfKey(shadowCache.key(head.pipeline))
            }

            for chunk in chunks
            {
                let bucket = buckets[shadowFirst + cast(u64, run) * chunks + chunk]
                if bucket.capacity
                {
                    let meshBuffers: [3] u32 = [.clusterPages.chunks[chunk].storage.index, 0, 0]

                    culling.shadowBuckets.add({view: head.shadow, primitive: head.item.primitive, pipeline: head.pipeline, chunk: chunk,
                                               position: bucket.slots, arguments: bucket.commands, count: bucket.count, capacity: bucket.capacity,
                                               meshRecord: bucket.meshRecord, meshPipeline: meshPipeline, meshBuffers: meshBuffers})
                }
            }
        }

        // Then the buckets of the seeded casters, view by view: their clusters, then their
        // classic levels.
        if shadowCasters.count
        {
            var meshPipelines: Array!{u32}
            for caster in shadowCasters
            {
                meshPipelines.add(shadowMeshes ? try .meshPipelineOfKey(shadowCache.key(caster.pipeline)) : PipelineCache.Missing)
            }

            // The camera does not determine the classic level of a directional
            // shadow. Bound each mesh's possible scales once per level, then omit
            // commands for levels that the GPU cannot select. A large instance
            // population keeps the entirely GPU-driven path.
            var scales: Array!{Vector2}
            let bounded = table.cullRecords.count == world.slotCount() and
                          world.slotCount() * shadowViews.count <= 65536 and
                          .meshFirst.count <= 65536
            if bounded
            {
                scales.resize(.meshFirst.count)
            }

            var at = shadowSeedFirst
            for view in shadowViews
            {
                let shadow = ref .shadows.views[view]
                let narrow = bounded and shadow.paged
                if narrow
                {
                    scales.fill(Vector2{Swag.F32.Max, -1})
                    let planes = CullPlanes.from(shadow.viewProjection)
                    let pixels = shadowTexels(shadow).pixels
                    for record, instance in table.cullRecords where record.mesh != NoMesh and record.mesh < scales.count
                    {
                        if planes.classify({record.center, record.extent}) == .Outside
                        {
                            continue
                        }

                        let scale = largestScale(world.transforms[instance]) * pixels
                        scales[record.mesh].x = Math.min(scales[record.mesh].x, scale)
                        scales[record.mesh].y = Math.max(scales[record.mesh].y, scale)
                    }
                }

                for caster, index in shadowCasters
                {
                    for chunk in chunks
                    {
                        let bucket = buckets[at]
                        at += 1
                        if bucket.capacity
                        {
                            let meshBuffers: [3] u32 = [.clusterPages.chunks[chunk].storage.index, 0, 0]

                            let meshPipeline = bucket.capacity <= taskCapacity ? meshPipelines[index] : PipelineCache.Missing
                            culling.shadowBuckets.add({view: cast(u32, view), primitive: caster.primitive, pipeline: caster.pipeline, chunk: chunk,
                                                       position: bucket.slots, arguments: bucket.commands, count: bucket.count, capacity: bucket.capacity,
                                                       meshRecord: bucket.meshRecord, meshPipeline: meshPipeline, meshBuffers: meshBuffers})
                        }
                    }
                }

                for caster in shadowCasters
                {
                    let gpu   = ref .primitives[caster.primitive]
                    let scale = narrow ? scales[caster.mesh] : Vector2{}
                    var first = gpu.levelResident
                    var last  = gpu.levelCount - 1
                    if narrow and scale.y >= 0 and not world.primitiveBoxes[caster.primitive].isEmpty()
                    {
                        let levels = streaming.meshes[streaming.byPrimitive[caster.primitive]].levels.toSlice()

                        // The shader searches from the coarsest level down. Include
                        // both sides of any floating-point threshold. A seed
                        // shortage uses the same tolerance in instancecull.
                        while last > gpu.levelResident and (.meshShadowError == 0 or levels[last].error * scale.x * 0.9999 > .meshShadowError)
                        {
                            last -= 1
                        }

                        first = last
                        while first > gpu.levelResident and (.meshShadowError == 0 or levels[first].error * scale.y * 1.0001 > .meshShadowError)
                        {
                            first -= 1
                        }
                    }

                    for level in gpu.levelCount
                    {
                        let bucket = buckets[at]
                        at += 1
                        if bucket.capacity and (not narrow or (scale.y >= 0 and (level >= first and level <= last)))
                        {
                            culling.shadowBuckets.add({view: cast(u32, view), primitive: caster.primitive, pipeline: caster.classic, chunk: ClusterPagePool.NoChunk,
                                                       position: bucket.slots, arguments: bucket.commands, count: bucket.count, capacity: bucket.capacity,
                                                       meshRecord: bucket.meshRecord, level: gpu.levelFirst + level})
                        }
                    }
                }
            }

            // The buckets of a view lie together ([[shadowClustersOf]]), whether its casters were
            // queued or seeded, in the order of their words.
            culling.shadowBuckets.sort(func(left, right: ShadowClusterBucket)->s32 => left.view != right.view ? left.view <=> right.view : left.position <=> right.position)
        }

        // A frame of more draws and clusters than the texels of the visibility buffer name
        // leaves it ([[VisibilityPass.MaxIds]]).
        if .visibilityFrame and .drawKeys.count + entries > VisibilityPass.MaxIds
        {
            .leaveVisibilityBuffer()
        }

        // The clusters the views that draw need stream from what the GPU reads back; the CPU no
        // longer measures them ([[measureMeshDemand]]).
        let pending = ref cut.frames[slot].pending
        for entry, index in culling.clusterItems
        {
            pending.add({entry.gateKey(), entry.limit})
            if entry.shadow == ClusterCutItem.NoShadow and culling.clusterViews[index].flags & ClusterCutView.Draw
            {
                culling.demanding.add(entry.item.id(), true)
            }
        }

        culling.entries  = cast(u32, entries)
        culling.clusters = true
        culling.occludes = occludes
        culling.seeded   = seeding
    }

    // Reads the feedback `words` of the gated primitives of the cut of frame `last`, casters then
    // camera views ([[ClusterSeedPrimitive.FeedbackWords]]), and the counters of its `header`: the
    // seeds and the words of the value pools it asked for. The classic levels they drew stream as
    // those of the CPU's draws do ([[shadowLevel]], [[cameraLevels]]). Each room takes what that
    // frame asked for ([[MeasuredRoom]]): one that held less grows past it and one that held far
    // more for several frames shrinks. A shadow view that lacked room can have cached classic
    // geometry in place of clusters. Camera-only pools have no effect on that cache.
    mtd readSeedFeedback(last: *const ClusterCutFrame, header, words: [..] const u32)
    {
        let culling = ref .gpuCulling
        culling.classicCasters  = 0
        culling.overflowCasters = 0
        culling.classicCameras  = 0
        culling.overflowCameras = 0
        let unseeded = header[GpuClusterCut.UnseededWord]
        culling.overflowSeeds = unseeded & ~GpuClusterCut.ShadowFallback
        if last.casters.count * ClusterSeedPrimitive.FeedbackWords != words.count
        {
            return
        }

        var shortSeeds, shortCamera, shortShadow = false
        if last.seedsFull
        {
            shortSeeds  = culling.seedRoom.observeShare(header[GpuClusterCut.SeedsWord], last.gatedSeeds, last.seedsFull)
            shortCamera = culling.cameraPool.observeShare(header[GpuClusterCut.CameraPoolWord], last.gatedPool, last.poolFull)
        }

        let atlas = .shadows.viewCount != 0 and not .shadows.views[0].paged
        if last.casterPoolFull and (not last.retainsShadows or header[GpuClusterCut.CasterPoolWord] > last.casterPoolWords)
        {
            shortShadow = culling.casterPool.observeShare(header[GpuClusterCut.CasterPoolWord], last.casterPoolWords, last.casterPoolFull)
        }

        let streaming = .meshStreaming
        for caster, index in last.casters
        {
            // A room never shrinks below every cluster of one instance, so that each run of
            // buckets holds a draw.
            let feedback = words[index * ClusterSeedPrimitive.FeedbackWords until (index + 1) * ClusterSeedPrimitive.FeedbackWords]
            var clusters = 1_u64
            if streaming and
               caster.primitive < streaming.byPrimitive.count and
               streaming.byPrimitive[caster.primitive] != MeshStreaming.NotStreamed
            {
                clusters = streaming.meshes[streaming.byPrimitive[caster.primitive]].clusters.clusters.count
            }

            if caster.camera
            {
                culling.classicCameras  += feedback[0]
                culling.overflowCameras += feedback[1]
                shortCamera = culling.cameraRoom(caster.primitive).observe(feedback[2], caster.room, clusters) or shortCamera
            }
            else
            {
                // Keep the masks until an arrival consumes them. Feedback may
                // arrive after an upload, in which case schedule the repair now.
                if caster.paged and streaming and caster.primitive < streaming.byPrimitive.count
                {
                    let index = streaming.byPrimitive[caster.primitive]
                    if index < .shadows.virtual.geometry.count
                    {
                        let held = ref .shadows.virtual.geometry[index]
                        held.tracked = true
                        if held.observeClusterFeedback(caster.stamp, feedback[5])
                        {
                            .shadows.virtual.repeatedFeedback += 1
                        }

                        if held.resident < caster.resident
                        {
                            held.dirty |= feedback[6]
                        }
                        else
                        {
                            held.classic |= feedback[6]
                        }
                    }
                }

                culling.classicCasters  += feedback[0]
                culling.overflowCasters += feedback[1]
                if feedback[1]
                {
                    discard .shadows.virtual.fallbackCasters.add(caster.primitive)
                }

                if not last.retainsShadows or feedback[2] > caster.room
                {
                    shortShadow = culling.casterRoom(caster.primitive).observe(feedback[2], caster.room, clusters) or shortShadow
                }
            }

            // A primitive whose levels changed since keeps its demand from the draws to come.
            if not feedback[0] or
               not streaming or
               caster.primitive >= streaming.byPrimitive.count or
               streaming.byPrimitive[caster.primitive] == MeshStreaming.NotStreamed or
               feedback[4] > .primitives[caster.primitive].levelCount
            {
                continue
            }

            // The camera's classic instances measure the screen as [[measureMeshDemand]] does.
            .noteDrawnLevel(caster.primitive, .primitives[caster.primitive].levelCount - feedback[4])
            let streamed = ref streaming.meshes[streaming.byPrimitive[caster.primitive]]
            if caster.camera
            {
                streamed.scale = Math.max(streamed.scale, cast #bit (f32, feedback[3]))
                streamed.seen  = true

                // Even when the gate chose the classic draw, it still needs the
                // root to make the same choice next frame. Otherwise expiration
                // switches a visible instance back to CPU LOD selection. Refresh
                // only resident pages, leaving their eviction priority unchanged.
                let dag = ref streamed.clusters
                if not dag.isEmpty()
                {
                    let root = dag.groups[dag.root()]
                    for child in root.firstChild until root.firstChild + root.childCount
                    {
                        if dag.clusters[child].resident
                        {
                            dag.clusters[child].needed = streaming.plans
                        }
                    }
                }
            }
            else
            {
                streamed.shadow = Math.max(streamed.shadow, cast #bit (f32, feedback[3]))
                if atlas
                {
                    streamed.casters.add(cast #bit (f32, feedback[3]), streaming.plans)
                }
            }
        }

        if shortSeeds or
           shortCamera or
           shortShadow or
           culling.overflowCasters or
           culling.overflowCameras or
           culling.overflowSeeds
        {
            culling.overflows += 1
        }

        // A caster short of room drew its classic level, which its view must not retain.
        if culling.overflowCasters or shortShadow or (unseeded & GpuClusterCut.ShadowFallback) != 0
        {
            .shadows.castersShort = true
        }

        // The per-primitive counters identify the affected casters. Only a shortage
        // without that feedback needs to revisit the entire cache.
        if not culling.overflowCasters and (shortShadow or (unseeded & GpuClusterCut.ShadowFallback) != 0)
        {
            .shadows.virtual.redrawDrawn()
        }
    }

    // Adds to the demand of the next plan the clusters a frame's cuts needed, `words` holding the
    // value each needs for every cluster of every mesh of the tables, in order
    // ([[GpuClusterCut.feedback]]), as [[measureMeshClusters]] would for the same views.
    mtd readClusterDemand(words: [..] const u32)
        where ends any MeshStreaming.cutClusters
    {
        let streaming = .meshStreaming
        if not streaming or
           .clusterTables.revision != streaming.clusterRevision or
           .clusterTables.meshes.count != streaming.meshes.count
        {
            return
        }

        var base = 0_u64
        for mesh, number in .clusterTables.meshes
        {
            let streamed = ref streaming.meshes[number]
            for cluster in mesh.clusterCount where words[base + cluster]
            {
                let value = cast #bit (f32, words[base + cluster])
                streaming.cutClusters.add({cast(u32, number), cast(u32, cluster), Math.min(value, MeshClusterDag.RootPriority) * streamed.priority})
            }

            base += mesh.clusterCount
        }
    }

    // Declares the cut of the frame in `graph` before the passes that draw its buckets, and returns
    // its cut buffer, which those passes read.
    mtd declareClusterCut(graph: *RenderGraph, recorders: *Array!{IRenderPass})->GraphResource
        where recorders keeps me
        where ends graph
        where ends recorders
    {
        let culling = ref .gpuCulling
        if culling.cutDeclared
        {
            return culling.cutPass.output
        }

        culling.cutDeclared      = true
        culling.cutPass.cut      = ref culling.cut
        culling.cutPass.output   = graph.importBuffer("cluster cut", culling.cut.output())
        culling.cutPass.readback = graph.importBuffer("cluster feedback", culling.cut.frames[culling.cut.current].readback, .CopyDest)
        culling.cutPass.stage    = .Whole

        // Seeded views come from the instance culling of the camera and of the shadow views,
        // between the reset of the cut and its traversal (std.prism.098).
        if culling.seeded and culling.instanced
        {
            culling.cutReset.cut    = ref culling.cut
            culling.cutReset.output = culling.cutPass.output
            culling.cutReset.stage  = .Reset
            let reset = graph.addPass("cluster cut reset", .Compute)
            graph.write(reset, culling.cutReset.output)
            recorders.add(ref culling.cutReset)
            .declareInstancePass(graph, recorders, culling.cutPass.output)
            if .viewState.shadowCulling.seedsCut
            {
                discard .declareShadowCulling(graph, recorders, culling.cutPass.output)
            }

            culling.cutPass.stage = .Traversal
        }

        let pass = graph.addPass("cluster cut", .Compute)
        graph.write(pass, culling.cutPass.output)
        graph.use(pass, culling.cutPass.readback, .CopyDest)
        culling.cutPass.visibility = {}
        if culling.occludes
        {
            culling.cutPass.visibility = graph.importBuffer("cluster visibility", culling.cut.visibility)
            graph.read(pass, culling.cutPass.visibility)
            graph.write(pass, culling.cutPass.visibility)
        }

        recorders.add(ref culling.cutPass)
        return culling.cutPass.output
    }
}

// Pads `words` to whole elements of four words and returns them as elements.
private func elementsOf(words: *Array!{u32})->[..] const Vector4
{
    while words.count % 4
    {
        words.add(0)
    }

    return Swag.makeSlice(cast([*] const Vector4, words.toSlice().buffer), words.count / 4)
}
