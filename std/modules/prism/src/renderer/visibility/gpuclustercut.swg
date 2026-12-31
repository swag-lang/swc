#global internal

using Core, Core.Math, Core.Math.Geometry

impl Shading.CutView
{
    // Returns the record of `view` for the hierarchy of mesh `mesh`.
    func of(view: MeshClusterView, mesh: u32)->Shading.CutView
    {
        return {planes: planesOf(view.frustum), model: numbersOf(view.transform), depth: numbersOf(view.depth), eye: numbersOf(view.eye),
                pixels: view.pixels, scale: view.scale, error: view.error, mesh: mesh,
                flags: (view.shadow ? Shadow : 0) | (view.resident ? Resident : 0)}
    }
}

impl MeshClusterDag
{
    // Prepares the index bounds once for this immutable hierarchy.
    mtd prepareCutIndexBounds()
    {
        if not .cutIndexBoundsReady
        {
            .cutIndexBounds = ClusterCutTables.indexBounds(me)
            .cutIndexBoundsReady = true
        }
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
    residencyPending: bool    // Page placements changed since this mesh's residency was computed.
    residencyDirty:   bool    // Its updated words are waiting for an upload.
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
    headers:        Array!{u32}         // The mesh headers at the start of the topology buffer.
    topologyWords:  u64                 // Words published in the topology buffer, including padding.
    residency:      ElementArray
    meshes:         Array!{ClusterCutMesh}
    residencyWords: Array!{u32}
    chunkPages:     Array!{Array!{u32}}    // Resident pages of each mesh, by chunk, for its draw bucket limits.
    pendingResidency: Array!{u32}        // Meshes whose page placements have changed.
    dirty:            Array!{u32}        // Meshes whose updated residency the GPU has not received.
    revision:       u64                    // Revision of the hierarchies the tables hold.
    levels:         u32                    // The most levels of a hierarchy, which bound the waves of the cut's traversal.
    pipelines:      [3] PipelineHandle     // The reset, the cut, then the occlusion test of the second phase.
}

impl ClusterCutTables
{
    // Words of a mesh header, a group record and a cluster record in the tables.
    const MeshWords    = 9_u32
    const GroupWords   = 18_u32
    const ClusterWords = Shading.ClusterWords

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
        where ends .headers
        where ends .residencyWords
    {
        .meshes.clear()
        .meshes.resize(dags.count)
        defer #fail .meshes.clear()
        .headers.clear()
        .headers.resize(dags.count * MeshWords)
        .residencyWords.clear()
        .chunkPages.clear()
        .chunkPages.resize(dags.count)
        .pendingResidency.clear()
        .dirty.clear()
        .levels = 0
        var words: Array!{u32}
        var levels: Array!{u32}
        words.resize(.headers.count)
        for dag, number in dags
        {
            .packMesh(dag, cast(u32, number), 0, ref words, ref levels)
        }

        for word, index in .headers
        {
            words[index] = word
        }

        try .tables.write(device, elementsOf(ref words), headroom: ElementArray.SnapshotHeadroom)
        try .residency.write(device, elementsOf(ref .residencyWords), headroom: ElementArray.SnapshotHeadroom)
        .topologyWords = words.count
    }

    // Packs a hierarchy following `first` words of existing topology.
    private mtd packMesh(dag: *const MeshClusterDag, number: u32, first: u64, words: *Array!{u32}, levels: *Array!{u32})
    {
        let groupCount   = cast(u32, dag.groups.count)
        let clusterCount = cast(u32, dag.clusters.count)
        let groups       = cast(u32, first + words.count)
        let parents      = groups + groupCount * GroupWords
        let clusters     = parents + cast(u32, dag.parents.count)
        let residency    = cast(u32, .residencyWords.count)
        .meshes[number] = {groups, groupCount, clusters, clusterCount, residency}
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
        .headers[header]     = groups
        .headers[header + 1] = groupCount
        .headers[header + 2] = parents
        .headers[header + 3] = clusters
        .headers[header + 4] = clusterCount
        .headers[header + 5] = levelCount
        .headers[header + 6] = residency
        .headers[header + 7] = residency + groupCount
        .headers[header + 8] = NoBounds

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

        var computed: Array!{u32}
        var bounds = dag.cutIndexBounds.toSlice()
        if not dag.cutIndexBoundsReady
        {
            computed = indexBounds(dag)
            bounds = computed.toSlice()
        }

        if bounds.count
        {
            .headers[header + 8] = cast(u32, first + words.count)
            words.add(bounds)
        }

        discard .setResidency(number, dag, [], trackChanges: false)
    }

    // Publishes newly read hierarchies into empty catalog entries. Existing ranges
    // keep their offsets, copying their prefix on Vulkan when a buffer grows.
    mtd appendHeaders(device: IDevice, streaming: *MeshStreaming)->bool fail
    {
        let pending = streaming.newClusterHeaders.toSlice()
        if not pending.count or .meshes.count != streaming.meshes.count or
           .revision >= streaming.clusterRevision or streaming.clusterRevision - .revision != pending.count
        {
            return false
        }

        var topology  = .topologyWords
        var residency = .residencyWords.count
        for number in pending
        {
            if number >= .meshes.count or .meshes[number].groupCount
            {
                return false
            }

            let dag = ref streaming.meshes[number].clusters
            if dag.isEmpty()
            {
                return false
            }

            dag.prepareCutIndexBounds()
            topology  += dag.groups.count * GroupWords + dag.parents.count + dag.clusters.count * ClusterWords + dag.cutIndexBounds.count
            residency += dag.groups.count + dag.clusters.count * 3
        }

        let topologyCount = (topology + 3) / 4
        let residencyCount = (residency + 3) / 4
        let first = .residencyWords.count / 4
        var nextTopology, nextResidency: ElementArray
        defer #fail nextTopology.release(device)
        defer #fail nextResidency.release(device)
        if topologyCount > .tables.count or residencyCount > .residency.count
        {
            if device is VulkanDevice as vulkan
            {
                try growTable(vulkan, ref .tables, ref nextTopology, topologyCount, .topologyWords / 4)
                try growTable(vulkan, ref .residency, ref nextResidency, residencyCount, first)
            }
            else
            {
                return false
            }
        }

        // The written headers are the publication. If any write fails, the
        // next refresh rebuilds the catalog before another cut can use it.
        defer #fail .meshes.clear()
        var words:      Array!{u32}
        var levels:     Array!{u32}
        var placements: Array!{ClusterPlacement}
        for number in pending
        {
            let dag = ref streaming.meshes[number].clusters
            .packMesh(dag, number, .topologyWords, ref words, ref levels)
            .setPageResidency(number, dag, ref placements, trackChanges: false)
        }

        discard elementsOf(ref words)
        let all = elementsOf(ref .residencyWords)
        let residencyTarget = nextResidency.buffer.isValid() ? ref nextResidency : ref .residency
        try residencyTarget.writeAt(device, first, all[first until all.count])

        // The new tail and the disjoint header ranges share one topology upload.
        var writes: Array!{BufferWrite}
        writes.add({offset: .topologyWords * #sizeof(u32),
                    data: Swag.makeSlice(cast([*] const u8, words.toSlice().buffer), words.count * #sizeof(u32))})
        for number in pending
        {
            let start = cast(u64, number) * MeshWords
            let data  = Swag.makeSlice(cast([*] const u8, ref .headers[start]), MeshWords * #sizeof(u32))
            writes.add({offset: start * #sizeof(u32), data: data})
        }

        let target = nextTopology.buffer.isValid() ? nextTopology.buffer : .tables.buffer
        try device.writeBufferRanges(target, writes.toSlice())
        .tables.publishSnapshot(device, ref nextTopology)
        .residency.publishSnapshot(device, ref nextResidency)
        .topologyWords += words.count
        return true
    }

    // Keeps the uploaded prefix on the device while reserving room for the append.
    private func growTable(device: *VulkanDevice, current: *const ElementArray, next: *ElementArray, count, kept: u64) fail
    {
        if count <= current.count
        {
            return
        }

        let capacity = count + Math.min(ElementArray.SnapshotHeadroom, count / 4)
        next.concurrentRead = current.concurrentRead
        try next.replace(device, capacity, [], minimumCapacity: count)
        if kept
        {
            try device.copyUploadBufferPrefix(current.buffer, next.buffer, kept * #sizeof(Vector4))
        }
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
    mtd setResidency(mesh: u32, dag: *const MeshClusterDag, placements: [..] const ClusterPlacement, trackChanges = true)->bool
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

        if changed and trackChanges
        {
            .markResidencyUpload(mesh)
        }

        return changed
    }

    // An appended header initializes its own residency. Existing meshes still need their
    // changes queued across a revision change, since the append leaves their ranges in place.
    mtd markPageResidency(streaming: *const MeshStreaming, mesh: u32)
    {
        if .meshes.count != streaming.meshes.count or not .meshes[mesh].groupCount
        {
            return
        }

        let entry = ref .meshes[mesh]
        if not entry.residencyPending
        {
            entry.residencyPending = true
            .pendingResidency.add(mesh)
        }
    }

    // Converts the page pool addresses of a mesh into its shader-visible residency.
    mtd setPageResidency(mesh: u32, dag: *const MeshClusterDag, placements: *Array!{ClusterPlacement}, trackChanges = true)
    {
        let counts = ref .chunkPages[mesh]
        counts.clear()
        placements.clear()
        placements.resize(dag.clusters.count)
        for cluster, index in dag.clusters where cluster.resident and cluster.place.chunk != ClusterPagePool.NoChunk
        {
            let chunk = cluster.place.chunk
            if counts.count <= chunk
            {
                counts.resize(cast(u64, chunk) + 1)
            }

            counts[chunk] += 1
            placements[index] = {cluster.place.corner(), chunk}
        }

        discard .setResidency(mesh, dag, placements.toSlice(), trackChanges)
    }

    // Queues one upload for a mesh with updated residency words.
    mtd markResidencyUpload(mesh: u32)
    {
        let entry = ref .meshes[mesh]
        if not entry.residencyDirty
        {
            entry.residencyDirty = true
            .dirty.add(mesh)
        }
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

        for mesh in .dirty
        {
            .meshes[mesh].residencyDirty = false
        }

        .dirty.clear()
    }

    // The reset, the cut, then the occlusion test.
    const ModeCount = 3
    private const SwagStages: [ModeCount] StageSource = #run [swagStageOf("resetCut"), swagStageOf("cutClusters"), swagStageOf("testClusters")]

    // Returns the text of a stage of the cut.
    private func swagStageOf(entry: string)->StageSource
    {
        return stageOf(entry, [SwagCommon, SwagCullRecords, Renderer.SwagLod, Renderer.SwagCutRecords, swagFile("clustercut.swg", #include("shaders/clustercut.swg"))])
    }

    // Returns the stage of pass `mode`.
    func shaders(mode: u64)->ShaderSources
    {
        return {compute: SwagStages[mode], name: "clustercut.comp"}
    }

    // The first resident page can arrive mid-frame. Start its three compute
    // stages with instance culling to avoid compiling on that draw.
    func queuePipelines(device: Gpu.IPipelinePreparation)
        where ends any DebugDraw.Hud.groups
        where ends device
    {
        for index in ModeCount
        {
            device.prepareCompute({shaders: shaders(index), pushConstantBytes: cast(u32, #sizeof(Shading.ClusterCutPush))})
        }
    }

    // Keep conventional draws until the whole cut is ready.
    mtd adoptPipelines(device: *VulkanDevice)
    {
        for index in ModeCount where not .pipelines[index].isValid()
        {
            .pipelines[index] = device.adoptCompute({shaders: shaders(index), pushConstantBytes: cast(u32, #sizeof(Shading.ClusterCutPush))})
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

        for index in ModeCount where not .pipelines[index].isValid()
        {
            .pipelines[index] = try device.createComputePipeline({shaders: shaders(index), pushConstantBytes: cast(u32, #sizeof(Shading.ClusterCutPush))})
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
        .headers.clear()
        .topologyWords = 0
        .residency.release(device)
        .meshes.clear()
        .residencyWords.clear()
        .chunkPages.clear()
        .pendingResidency.clear()
        .dirty.clear()
        .revision = 0
        .levels   = 0
    }
}

// The indirect draws of one bucket in the cut buffer.
struct ClusterCutBucket
{
    using draws: Shading.CutBucket
    meshRecord:  u32      // Word of the arguments of its mesh task draw: a task workgroup per 32 draws.
    cameraInstances: bool     // Camera instances have no caster offset array.
    instanced:   bool     // Whether its draws take the same indices, from one command that counts them as its instances.
}

impl ClusterCutBucket
{
    // Words that each draw takes: its slot and its offset, after its arguments unless one command draws them all.
    mtd const entryWords()->u64 => .instanced ? (.cameraInstances ? 1 : 2) : GpuClusterCut.ArgumentWords + 2
}

// The cut of cluster hierarchies on the GPU for the frames of one view (std.prism.012): the rule
// of [[MeshClusterDag.cut]], [[MeshClusterDag.drawn]] and [[MeshClusterDag.demand]] for every
// instance and view of a frame in one compute pass, `shaders/clustercut.swg`, over the tables
// of [[ClusterCutTables]].
//
// The pass works on one queue of (view, group) entries shared by every view (std.prism.098): a
// setup resolves each view and queues its root, waves expand the queue level by level, then
// passes over the whole queue raise the values, remove what the resident cut cannot refine and
// list the clusters each cut draws. Each step is an indirect dispatch of one invocation per entry
// it works on, so a view of many groups spreads over as many workgroups as many views do
// ([[Shading.ClusterCutStep]]).
//
// Each frame slot has the views of its frame and the table of its buckets, written by the CPU in
// upload memory, and a cut buffer in device memory: the length of the drawn list, the length of
// the list of clusters the second phase of occlusion tests, and spare words,
// the indices of the wanted cut of each view, the demand of each cluster of every mesh when a
// resident view asks for clusters, the count of draws of each bucket, the arguments of the mesh
// task draw of each bucket (a task workgroup per 32 draws), the value of each group for
// each view then whether its resident cut refines it, the drawn list, a pair (view, cluster) per
// cluster a view without `Draw` draws, then the indexed indirect arguments and instance slots
// of each bucket. With occlusion, a bounded list of (view, cluster) pairs for the second
// phase follows the buckets. The header, the wanted indices and the demand are copied to a readback buffer of
// the slot, which the CPU reads once the slot's work completes ([[GpuClusterCut.feedback]]).
//
// With occlusion ([[ClusterOcclusion]]), the cut of a view that draws keeps for the first phase
// the clusters in view that were visible in the frame before, and lists clusters for the
// second phase ([[ClusterOcclusionPass]]) as room allows. A cluster with no room draws in the
// first phase. The second phase tests the listed clusters against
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
    pipelines: [3] PipelineHandle         // Those of the tables.
    constants: Shading.ClusterCutPush     // Of the current frame.

    demand:         Array!{MeshClusterDemand}     // Read back for the next streaming batch.
    demandView:     StreamingDemandView
    demandRevision: u64

    visibility:           BufferHandle     // The visibility of the views of the last frame that occluded.
    visibilityDescriptor: Descriptor
    visibilityCapacity:   u64             // Words.
    classicHistory:       BufferHandle     // One packed generation and classic level per camera draw.
    classicDescriptor:    Descriptor
    classicCapacity:      u64             // Words.
    classicStride:        u32             // Allocated words per slot. Zero after a view restart.
    classicActive:        bool            // Whether this frame reads and writes the history.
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
    hysteresis:     f32           // Fraction of the classic level's error tolerance reserved for coarsening.
}

// How the instance culling of a frame seeds the camera's views of the hierarchies, and those of the
// shadow views it culls on the GPU (std.prism.098): each instance it keeps of a primitive with a
// seeding appends a seed, its slot, primitive and view, and the cut builds the view of that
// instance itself, so the CPU queues no view per instance or caster.
struct ClusterSeeding
{
    primitives:      [..] const Shading.CutPrimitive = []     // One per primitive of the renderer; none without seeding.
    shadows:         [..] const Shading.CutShadow    = []     // One per shadow view whose casters it seeds, in the order of [[ShadowCulling.ordinals]].
    gates:           [..] const u32 = []                      // The gate record of each primitive whose casters it seeds ([[Shading.CutPrimitive.gates]]).
    feedbackWords:   u64                                      // Words of the feedback of the primitives whose casters it seeds ([[GpuClusterCut.FeedbackWords]]), after the wanted indices of the views.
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
    visibilityLimit: u64 = Swag.U64.Max     // Most words of that visibility ([[GpuClusterCut.visibilityLimit]]): past them, the cut does not occlude.
    drawTable:       u32     // Buffer table entry of the draw records, where the views read their transforms.
    cullTable:       u32     // Buffer table entry of the culling flags, where the history reads the slot generation.
    classicStride:   u32     // At least the primitive offset plus one of each camera gate that switches levels.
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

// How the cut of a frame splits its draws in two phases against the depth pyramid of the first
// ([[GpuClusterCut]]).
struct ClusterOcclusion
{
    occludes:       bool          // Whether the frame splits its draws.
    lateClassic:    bool          // Gated instances may reappear in the second G-buffer pass.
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
    outputSpare:      u32     // Frames in a row that used less than half of a large cut buffer.
    tailWords:        u64     // Words the last frame kept after its cut ([[GpuClusterCut.reserveTail]]).
    outputCapacity:   u64     // Words.
    used:             u64     // Words of the cut buffer the cut of the current frame fills; the instances culled beside it follow ([[GpuClusterCut.reserveTail]]).
    readback:         BufferHandle
    readbackData:     [..] const u32 = []
    readbackCapacity: u64                               // Words.
    feedbackViews:    u32                               // Views of the last frame recorded in the slot.
    feedbackCasters:  u32                               // Words of the feedback of its seeded casters, after the wanted indices of the views.
    feedbackDemand:   u32                               // Words of the demand of that frame, after them.
    demandActivity:   u64                               // Changes when a streamed hierarchy is deactivated.
    demandRevision:   u64                               // Revision of the tables whose clusters that demand counts.
    demandView:       StreamingDemandView
    demandBatch:      u32                               // Camera batch that submitted this feedback.
    demandRead:       bool
    demandTicket:     SubmitTicket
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
    slot:       u32     // The instance slot of the draw,
    generation: u32     // and its generation then.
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

// What the last cuts read back of each draw decided. A decision goes with its instance, not with the slot that it leaves, and
// the ones that nothing asks for any more are dropped as the table grows.
struct ClusterGates
{
    items: HashTable!{ClusterGateKey, ClusterGate}
    frame: u64           // Feedbacks read, the age of the decisions.
    limit: u64 = 256     // Decisions held before the next sweep.
}

struct ClusterGate
{
    generation: u32      // Generation of the instance slot.
    draws:      bool     // Whether it draws its clusters.
    used:       u64      // [[ClusterGates.frame]] of its last use.
}

impl ClusterGates
{
    // Feedbacks a decision stays without a use.
    const MaxAge = 1024_u64

    // Returns whether the draw `item` of `world` draws its clusters in the view `view`: it does until a cut decides.
    mtd draws(world: *const RenderWorld, item: DrawItem, view: u64)->bool
    {
        let found = .items.tryFind({item.id(), view})
        if not found or found.value.generation != world.generations[item.instance]
        {
            return true
        }

        found.value.used = .frame
        return found.value.draws
    }

    // Keeps the decision of a cut, unless its instance left since.
    mtd keep(world: *const RenderWorld, entry: ClusterGateEntry, draws: bool)
        where ends .items
    {
        if entry.slot < world.slotCount() and world.generations[entry.slot] == entry.generation
        {
            .items.add(entry.key, {entry.generation, draws, .frame})
        }
    }

    // Ends a feedback, and drops the decisions out of use when the table has doubled.
    mtd endFeedback()
        where ends .items
    {
        .frame += 1
        if .items.count <= .limit
        {
            return
        }

        var old: Array!{ClusterGateKey}
        for key, gate in .items where .frame - gate.used > MaxAge
        {
            old.add(key)
        }

        for key in old
        {
            .items.remove(key)
        }

        .limit = Math.max(.items.count * 2, 256)
    }

    mtd clear()
        where ends .items
    {
        .items.clear()
        .limit = 256
    }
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
    room:         u32     // Draws its clusters may take across the buckets of a view.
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

#assert(#sizeof(Shading.ClusterCutPush) == 31 * 4)
#assert(#sizeof(Shading.ClusterMesh) == ClusterCutTables.MeshWords * 4 and
        #sizeof(Shading.ClusterGroup) == ClusterCutTables.GroupWords * 4 and
        #sizeof(Shading.Cluster) == ClusterCutTables.ClusterWords * 4 and
        #sizeof(Shading.ClusterBounds) == ClusterCutTables.BoundWords * 4)

impl GpuClusterCut
{
    // Words of the cut buffer before the wanted indices of each view.
    const HeaderWords = cast(u32, #sizeof(Shading.CutHeader) / #sizeof(u32))

    // Words of the indexed indirect arguments of one draw.
    const ArgumentWords = 5_u32

    // Words of the arguments of a mesh task draw.
    const MeshTaskWords = 3_u32

    // Words of the visibility of a view before its bits: instance slot, mesh and stamp.
    const VisibilityHeader = 3_u64

    // A late test holds a view and a cluster. Keep this optional list within 32 MiB
    // and leave space for the parts of the cut that have to fit in the same binding.
    const LateTestWords = 2_u64
    const LateTestBudgetWords = 32_u64 * 1024 * 1024 / #sizeof(u32)

    private func fittingLateTests(requested, base, limitWords: u64)->u64
    {
        let room = limitWords - Math.min(base, limitWords)
        return Math.min(requested, Math.min(room, LateTestBudgetWords) / LateTestWords)
    }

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

    // Parts of the memory of the device that one pool of gated values takes at most.
    const GatedPoolShare = 128_u64

    // Parts of the memory of the device that the visibility of the views takes at most.
    const VisibilityShare = 16_u64

    // Returns the most words of the visibility of the views. It holds the clusters of the largest
    // seeded mesh for every instance slot of the world: a world of millions of slots would take
    // gigabytes, for a history that only saves the draws of hidden clusters.
    func visibilityLimit(memory: DeviceMemory)->u64
        => memory.heapCount ? memory.localSize() / VisibilityShare / #sizeof(u32) : Swag.U64.Max

    // Reports whether `queued` words of the views the CPU queues, and `slotWords` words of each of
    // `slots` instance slots, hold in `limit` words.
    func visibilityFits(queued, slots: u64, slotWords: u32, limit: u64)->bool
        => queued <= limit and (not slotWords or slots <= (limit - queued) / slotWords)

    // A view needs its header and separate bitsets for clusters and groups.
    func keepsHistory(offset, clusters, groups, stride: u32)->bool
        => cast(u64, offset) + VisibilityHeader + (cast(u64, clusters) + 31) / 32 + (cast(u64, groups) + 31) / 32 <= stride

    // Returns the most words of a pool of gated values: the camera's or the casters'. A view that
    // finds no room there draws its classic level, while a buffer that holds every group of every
    // instance of a forest would not fit in the memory of the device.
    func gatedPoolLimit(memory: DeviceMemory)->u64
        => memory.heapCount ? Math.max(memory.localSize() / GatedPoolShare / #sizeof(u32), 1024 * 1024) : Swag.U64.Max

    // Returns the most seeds of the gated views: their resolved records take twice the room of a pool
    // of gated values. An instance that finds no seed draws its classic level, while a record for
    // every instance of a forest in every view would take gigabytes before a frame measures them.
    func gatedSeedLimit(memory: DeviceMemory)->u64
        => memory.heapCount ? gatedPoolLimit(memory) * 2 / ResolvedWords : Swag.U64.Max

    // Returns the words of the cut buffer that a view the CPU queues takes: the values of its
    // groups, their places in the queue, its resolved record, and its clusters in a bucket.
    func queuedViewWords(groups, clusters: u64)->u64
        => groups * (ViewGroupWords + 2) + ResolvedWords + clusters * (ArgumentWords + 2)

    // Header words of the cut buffer that count the groups the traversal of every view visited,
    // the clusters in view their normal cones left out, the most workgroups a step dispatched,
    // and the frames whose resident cuts needed a workgroup per view.
    const VisitedWord = #offsetof(Shading.CutHeader.visited) / #sizeof(u32)
    const AwayWord    = #offsetof(Shading.CutHeader.faced) / #sizeof(u32)
    const WidestWord  = #offsetof(Shading.CutHeader.widest) / #sizeof(u32)
    const PassesWord  = #offsetof(Shading.CutHeader.converged) / #sizeof(u32)

    // Header words that count the words of the value pool the seeded casters asked for, the seeds
    // the instance culling appended for gated views and the words of the value pool the camera's
    // gated views asked for, room or not, and the views that fell back to a classic level when no
    // seed was available. The high bit records whether any such view cast shadows.
    const CasterPoolWord = #offsetof(Shading.CutHeader.casterPool) / #sizeof(u32)
    const SeedsWord      = #offsetof(Shading.CutHeader.gatedSeeds) / #sizeof(u32)
    const CameraPoolWord = #offsetof(Shading.CutHeader.gatedPool) / #sizeof(u32)
    const UnseededWord   = #offsetof(Shading.CutHeader.unseeded) / #sizeof(u32)
    const ShadowFallback = 0x8000_0000_u32

    // Header words that count the groups left hidden at the end of the frame, whose descent the
    // traversal skipped, and the groups the first phase left hidden that the second descended.
    const HiddenWord  = #offsetof(Shading.CutHeader.hiddenGroups) / #sizeof(u32)
    const RevivedWord = #offsetof(Shading.CutHeader.revivedGroups) / #sizeof(u32)

    // Words of the work block that count the hidden groups the descent queued again, the gated
    // views that hid groups and that their bounds decided, and those they left undecided, which
    // descended them (std.prism.135).
    const DescendedWord    = #offsetof(Shading.CutWork.descended) / #sizeof(u32)
    const BoundDecidedWord = #offsetof(Shading.CutWork.decided) / #sizeof(u32)
    const UndecidedWord    = #offsetof(Shading.CutWork.undecided) / #sizeof(u32)

    // Words of the work block before the seeds: the counters of the queue, of the seeds and values
    // the gated views asked for, and the arguments of the indirect dispatches of the steps (see
    // `shaders/clustercut.swg`), then the words of a seed: its slot, primitive and view.
    const SeedHeader = #sizeof(Shading.CutWork) / #sizeof(u32)
    const SeedWords  = #sizeof(Shading.CutSeed) / #sizeof(u32)

    // Words of the work block where the arguments of the indirect dispatches start: of the setup,
    // of a wave, of a dispatch over the whole queue, of a residency pass, of a workgroup per
    // view, and of the late cluster tests.
    const SetupArgs    = #offsetof(Shading.CutWork.setup) / #sizeof(u32)
    const WaveArgs     = #offsetof(Shading.CutWork.wave) / #sizeof(u32)
    const QueueArgs    = #offsetof(Shading.CutWork.whole) / #sizeof(u32)
    const PassArgs     = #offsetof(Shading.CutWork.residency) / #sizeof(u32)
    const ConvergeArgs = #offsetof(Shading.CutWork.converge) / #sizeof(u32)
    const LateTestArgs = #offsetof(Shading.CutWork.lateTests) / #sizeof(u32)

    // Marks a step of one workgroup.
    const OneGroup = Swag.U64.Max

    // Residency passes over the whole queue before the cuts that still remove a group finish with a
    // workgroup per view.
    const ResidencyPasses = 3_u32

    // Words of the record of a view the setup resolves: that of [[Shading.CutView]], then the
    // length of its list of visited groups, its visibility, whether it is valid, then for a seeded
    // caster its gate record, its limit, its wanted indices, the clusters its resident cut draws,
    // its shadow view, its classic level, its texels and its choice, then the bounds of the
    // indices below the groups a gated camera view left hidden, their number, and whether it
    // descends them.
    const ResolvedWords = cast(u64, Shading.ResolvedWords)

    // Words of the feedback of a gated primitive.
    const FeedbackWords = #sizeof(Shading.CutFeedback) / #sizeof(u32)

    // Bits every stamp of a visit carries, which no value or index of the cut buffer does.
    const StampBits = 0xC000_0000_u32

    // Returns the readback of the last frame recorded in slot `slot`, whose work is complete: the
    // header, the wanted indices of each of its views, the feedback of the primitives whose casters
    // it seeded ([[GpuClusterCut.FeedbackWords]]), then the demand of each cluster of every mesh of the tables, when a view asked for clusters:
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
    mtd prepare(device: IDevice, tables: *ClusterCutTables, slot: u32, views: [..] const Shading.CutView, buckets: [..] ClusterCutBucket, occlusion: ClusterOcclusion = {}, seeding: ClusterSeeding = {}, camera: ClusterCutCamera = {}) fail
    {
        let limit = GpuCullBuffer.wordLimit(device)
        for required in [seeding.feedbackWords, seeding.runs, seeding.cameraRuns, seeding.seeds, seeding.poolWords, seeding.casterPoolWords] where required > limit
        {
            fail Errors.OverflowError{"the seeded cluster cut exceeds the storage binding"}
        }

        // The views, the bucket table, the visibility of each view, the camera, the seeding of each
        // primitive, then the seeded shadow views.
        let seeds       = seeding.primitives.count != 0
        let viewWords   = views.count * (#sizeof(Shading.CutView) / #sizeof(u32))
        let tableWords  = viewWords + buckets.count * (#sizeof(Shading.CutBucket) / #sizeof(u32))
        let frameWords  = tableWords + views.count
        let seedTable   = frameWords + #sizeof(Shading.CutFrame) / #sizeof(u32)
        let shadowTable = seedTable + seeding.primitives.count * (#sizeof(Shading.CutPrimitive) / #sizeof(u32))
        let gateTable   = shadowTable + seeding.shadows.count * (#sizeof(Shading.CutShadow) / #sizeof(u32))
        let inputWords  = gateTable + seeding.gates.count
        let inputCapacity = try GpuCullBuffer.grownWords(inputWords, limit)

        // The demand of the clusters of every mesh follows the wanted indices, when a view asks
        // for clusters, then the counts of the buckets and the arguments of their mesh task
        // draws; the reset zeroes them all.
        var asks = seeds
        for view in views where (view.flags & Shading.CutView.Resident) and not (view.flags & Shading.CutView.Measure)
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
        // demand, the bucket counts, their mesh task arguments, the room the seeded casters
        // reserved in each run, and the command of each instanced bucket, which the reset zeroes.
        let gated    = cast(u64, HeaderWords) + views.count
        let wanted   = gated + seeding.feedbackWords
        let counts   = wanted + demands
        let meshes   = counts + buckets.count
        let runs     = meshes + buckets.count * MeshTaskWords
        let shared   = runs + seeding.runs + seeding.cameraRuns
        var commons  = 0_u64
        for bucket in buckets where bucket.instanced
        {
            commons += ArgumentWords
        }

        let values   = shared + commons
        var groups   = 0_u64
        var pairs    = 0_u64
        var tests    = 0_u64
        var seedBits = 0_u64
        var resident = seeds
        for view in views
        {
            let mesh = tables.meshes[view.mesh]
            groups += mesh.groupCount
            if not (view.flags & (Shading.CutView.Draw | Shading.CutView.Measure))
            {
                pairs += mesh.clusterCount
            }

            if occlusion.occludes and (view.flags & Shading.CutView.Draw) and not (view.flags & Shading.CutView.Shadow)
            {
                let count = cast(u64, mesh.clusterCount)
                seedBits += VisibilityHeader + (count + 31) / 32
                tests    += count
            }

            resident = resident or (view.flags & Shading.CutView.Resident) != 0
        }

        // The work block, its seeds and the values of the seeded views follow those of the views,
        // which the reset zeroes; the traversal reads no value of a seeded view it has not
        // written. Then the record of each view the setup resolves, and the queue, which holds
        // every group of every view once, and when the traversal hides groups, every group of the
        // camera's seeded views a second time, for those the second phase descends again.
        let resetWords = values + groups * ViewGroupWords
        let seedBase   = resetWords
        let pool       = seedBase + SeedHeader + seeding.seeds * SeedWords
        let casterPool = pool + seeding.poolWords
        let resolved   = casterPool + seeding.casterPoolWords
        let queue      = resolved + (views.count + seeding.seeds) * ResolvedWords
        let baseQueue = groups + (seeding.poolWords + seeding.casterPoolWords) / ViewGroupWords
        let secondFirst = occlusion.occludes ? cast(u64, occlusion.buckets) : 0
        let secondEnd   = secondFirst * 2
        var firstWords  = 0_u64
        var secondWords = 0_u64
        for bucket, index in buckets
        {
            let entries = bucket.capacity * bucket.entryWords()
            if index >= secondFirst and index < secondEnd
            {
                secondWords += entries
            }
            else
            {
                firstWords += entries
            }
        }

        // The second phase may be omitted without dropping any draw. Keep the
        // second buckets' table entries so the shadow bucket indices stay valid.
        let mandatory = queue + baseQueue * 2 + pairs * 2 + firstWords
        // Instance visibility can still reject whole subtrees when per-cluster history
        // does not fit. Keep the CPU views and omit the seeded bitsets and their queues.
        let room = Math.min(limit, seeding.visibilityLimit)
        var stride = seeding.slotWords
        if seeds and occlusion.lateClassic and not visibilityFits(seedBits, seeding.slots, stride, room)
        {
            stride = 0
        }

        let revisits = seeds and stride and .groupOcclusion ? seeding.poolWords / ViewGroupWords : 0
        let extra = revisits * 2 + secondWords
        let fits = visibilityFits(seedBits, seeding.slots, stride, room)
        let occludes  = occlusion.occludes and fits and extra <= limit - Math.min(mandatory, limit)
        let hides          = occludes and seeds and stride and .groupOcclusion
        let queueSize      = baseQueue + (occludes ? revisits : 0)
        let listBase       = queue + queueSize * 2
        let testBase       = mandatory + (occludes ? extra : 0)
        tests = occludes ? fittingLateTests(Math.min(tests, LateTestBudgetWords) + (stride ? Math.min(seeding.tests, LateTestBudgetWords) : 0), testBase, limit) : 0
        let words = testBase + tests * LateTestWords
        let outputCapacity = try GpuCullBuffer.grownWords(words, limit)
        if occludes
        {
            try .reserveVisibility(device, seedBits + seeding.slots * stride, room)
            .stamp += occlusion.history ? 1 : 2
        }

        .classicActive = false
        if seeding.seeds and camera.hysteresis > 0 and seeding.classicStride and seeding.slots
        {
            .classicActive = try .reserveClassicHistory(device, seeding.slots, seeding.classicStride, limit)
        }

        if .frames.count <= slot
        {
            .frames.resize(slot + 1)
        }

        let frame = ref .frames[slot]
        if frame.viewData.count < inputWords
        {
            frame.releaseViews(device)
            frame.views = try device.createBuffer(BufferDesc{size: inputCapacity * #sizeof(u32), usage: .Storage, memory: .Upload}, [])
            frame.viewsDescriptor = try device.createBufferDescriptor(frame.views, 0, 0)
            var bytes = try device.mapBuffer(frame.views)
            frame.viewData = Swag.makeSlice(cast([*] u32, bytes.buffer), inputCapacity)
        }

        var refine     = values
        var visibility = 0_u64
        let records = Swag.makeSlice(cast([*] Shading.CutView, frame.viewData.buffer), views.count)
        for view, index in views
        {
            let mesh = tables.meshes[view.mesh]
            records[index]        = view
            records[index].values = cast(u32, refine)
            records[index].demand = Shading.CutNone
            if demands and (view.flags & Shading.CutView.Resident) and not (view.flags & Shading.CutView.Measure)
            {
                records[index].demand = cast(u32, wanted + bases[view.mesh])
            }

            refine += cast(u64, mesh.groupCount) * ViewGroupWords
            if occludes and (view.flags & Shading.CutView.Draw) and not (view.flags & Shading.CutView.Shadow)
            {
                frame.viewData[tableWords + index] = cast(u32, visibility)
                visibility += VisibilityHeader + (cast(u64, mesh.clusterCount) + 31) / 32
            }
            else if occludes
            {
                frame.viewData[tableWords + index] = 0
            }
        }

        let table = Swag.makeSlice(cast([*] Shading.CutBucket, frame.viewData.buffer + viewWords), buckets.count)
        var commands = listBase + pairs * 2
        var common   = shared
        for ref bucket, index in buckets
        {
            let capacity = not occludes and index >= secondFirst and index < secondEnd ? 0_u64 : bucket.capacity
            bucket.count          = cast(u32, counts + index)
            bucket.meshRecord     = cast(u32, meshes + index * MeshTaskWords)
            bucket.commands       = cast(u32, commands)
            bucket.slots          = cast(u32, commands + capacity * ArgumentWords)
            if bucket.instanced
            {
                bucket.commands = cast(u32, common)
                bucket.count    = cast(u32, common + 1)
                bucket.slots    = cast(u32, commands)
                common          += ArgumentWords
            }

            commands              += capacity * bucket.entryWords()
            table[index]          = bucket.draws
            table[index].capacity = cast(u32, capacity)
        }

        // The camera, then the seeding of each primitive with the demand of its mesh.
        deref cast(*Shading.CutFrame, frame.viewData.buffer + frameWords) = {
            eye: numbersOf(camera.eye),
            isPerspective: camera.perspective ? 1 : 0,
            direction: numbersOf(camera.direction),
            toClip: numbersOf(camera.viewProjection),
            lodEye: numbersOf(camera.lodEye),
            pixels: camera.pixels,
            error: camera.error,
            pool: cast(u32, pool),
            poolWords: cast(u32, seeding.poolWords),
            seedBits: cast(u32, seedBits),
            seedSlot: stride,
            lateClassic: occludes and occlusion.lateClassic ? occlusion.buckets : 0,
            shadows: cast(u32, shadowTable),
            resolved: cast(u32, resolved),
            queue: cast(u32, queue),
            queueSize: cast(u32, queueSize),
            casterPool: cast(u32, casterPool),
            casterWords: cast(u32, seeding.casterPoolWords),
            cameraRuns: cast(u32, runs + seeding.runs),
            primitives: cast(u32, seedTable),
            buckets: cast(u32, viewWords),
            gatedSeeds: cast(u32, seeding.gatedSeeds),
            gatedPool: cast(u32, seeding.gatedPool),
            cosine: clusterLodDepth(camera.viewProjection).w,
            classicHistory: .classicDescriptor.index,
            classicStride: .classicActive ? .classicStride : 0,
            cullTable: seeding.cullTable,
            hysteresis: camera.hysteresis}

        let seeded = Swag.makeSlice(cast([*] Shading.CutPrimitive, frame.viewData.buffer + seedTable), seeding.primitives.count)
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
            if primitive.mesh != Shading.CutNone
            {
                seeded[index].demand = cast(u32, wanted + bases[primitive.mesh])
                let mesh = tables.meshes[primitive.mesh]
                if not keepsHistory(primitive.visibility, mesh.clusterCount, mesh.groupCount, stride)
                {
                    seeded[index].visibility = Shading.CutNone
                }
            }

            for gate, kind in primitive.gates where gate != Shading.CutNone
            {
                seeded[index].gates[kind] = cast(u32, gateTable + gate)
                cast(*Shading.CutGate, ref gates[gate]).feedback += cast(u32, gated)
            }
        }

        let shadows = Swag.makeSlice(cast([*] Shading.CutShadow, frame.viewData.buffer + shadowTable), seeding.shadows.count)
        for shadow, index in seeding.shadows
        {
            shadows[index]      = shadow
            shadows[index].runs += cast(u32, runs)
        }

        // A buffer created anew holds no stamp of this frame only once its values are zeroed.
        // A large buffer that the frames stopped filling, as after the load of a scene, gives its
        // memory back to the streamed geometry.
        var fresh = false
        if frame.sparesOutput(words)
        {
            frame.releaseOutput(device)
        }

        frame.tailWords = 0
        if frame.outputCapacity < words
        {
            frame.releaseOutput(device)
            frame.output           = try device.createBuffer(BufferDesc{size: outputCapacity * #sizeof(u32), usage: .Storage | .Indirect | .CopySource}, [])
            frame.outputDescriptor = try device.createBufferDescriptor(frame.output, 0, 0)
            frame.outputCapacity   = outputCapacity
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
        frame.demandBatch     = 0
        frame.demandRead      = false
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
                                 outputs: frame.outputDescriptor.index,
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
        if occludes
        {
            let layout = HzbLayout.forCulling(occlusion.width, occlusion.height)
            with let push = ref .constants
            {
                .occlusion    = Shading.ClusterCutPush.HidesClusters | (me.hides ? Shading.ClusterCutPush.HidesGroups : 0)
                .visibility   = me.visibilityDescriptor.index
                push.stamp        = me.stamp
                .testBase     = cast(u32, testBase)
                .testCapacity = cast(u32, tests)
                .bucketCount  = occlusion.buckets
                .sampler      = occlusion.sampler
                push.levels       = layout.levels
                .viewSize     = [occlusion.width, occlusion.height]
                .pyramidSize  = [layout.width, layout.height]
            }
        }
    }

    // Makes the cut buffer of the current frame, once prepared, hold `words` more words after
    // those of the cut, where the frame culls its instances beside the cut ([[GpuCulling]]), and
    // returns the word where they start. A buffer that grows is created anew: the frame fills it
    // whole.
    mtd reserveTail(device: IDevice, words: u64)->u64 fail
    {
        let frame     = ref .frames[.current]
        let limit     = GpuCullBuffer.wordLimit(device)
        let mandatory = frame.used - cast(u64, .constants.testCapacity) * LateTestWords
        let room      = limit - Math.min(mandatory, limit)
        if words > room
        {
            fail Errors.OverflowError{Errors.mkString(Format.toString("the culling tail needs % words and the cut leaves %", words, room))}
        }

        let tests    = fittingLateTests(.constants.testCapacity, mandatory + words, limit)
        let base     = mandatory + tests * LateTestWords
        let required = base + words
        let capacity = try GpuCullBuffer.grownWords(required, limit)
        if frame.outputCapacity < required
        {
            frame.releaseOutput(device)
            frame.output           = try device.createBuffer(BufferDesc{size: capacity * #sizeof(u32), usage: .Storage | .Indirect | .CopySource}, [])
            frame.outputDescriptor = try device.createBufferDescriptor(frame.output, 0, 0)
            frame.outputCapacity   = capacity
            .constants.outputs     = frame.outputDescriptor.index
            .constants.resetWords  = .constants.listBase
        }

        .constants.testCapacity = cast(u32, tests)
        frame.used      = base
        frame.tailWords = words
        return base
    }

    // Makes the visibility of the views hold at least `words` words. Words created anew hold
    // nothing a view relies on: a header they happen to match only changes what the first phase
    // draws. A cut none of whose views keeps a word still gets a buffer, which the frame declares
    // to its graph: the first frames of a streamed scene occlude before any cluster is drawn.
    mtd reserveVisibility(device: IDevice, words, room: u64) fail
    {
        if .visibility.isValid() and .visibilityCapacity >= words
        {
            return
        }

        let capacity = try GpuCullBuffer.grownWords(words, Math.max(room, 1))
        .releaseVisibility(device)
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

    // Keep an unchanged stride when fewer primitives need history. A new stride changes every
    // slot's address, so it starts with a fresh zeroed buffer.
    mtd reserveClassicHistory(device: IDevice, slots: u64, stride: u32, limit: u64)->bool fail
    {
        #assert(MeshCook.MaxLevels <= 255)
        let retained = Math.max(.classicStride, stride)
        let row      = slots <= limit / retained ? retained : stride
        if slots > limit / row
        {
            return false
        }

        let words = slots * row
        if .classicStride == row and .classicCapacity >= words
        {
            return true
        }

        let capacity = try GpuCullBuffer.grownWords(words, limit)
        let buffer   = try device.createBuffer({size: capacity * #sizeof(u32), usage: .Storage}, [])
        defer #fail device.destroyBuffer(buffer)
        let descriptor = try device.createBufferDescriptor(buffer, 0, 0)
        .releaseClassicHistory(device)
        .classicHistory    = buffer
        .classicDescriptor = descriptor
        .classicCapacity   = capacity
        .classicStride     = row
        return true
    }

    mtd releaseClassicHistory(device: IDevice)
    {
        if .classicHistory.isValid()
        {
            device.destroyDescriptor(.classicDescriptor)
            device.destroyBuffer(.classicHistory)
        }

        .classicHistory    = {}
        .classicDescriptor = {}
        .classicCapacity   = 0
        .classicStride     = 0
        .classicActive     = false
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
        .dispatchStep(commands, constants, LateTestArgs)
    }

    // Records the part of the second phase that tests the groups the traversal could leave hidden
    // and descends those that show, as [[recordTraversal]] does over its own part of the queue,
    // with `constants`, which name the pyramid.
    mtd const recordHidden(commands: *CommandList, constants: Shading.ClusterCutPush)
        where ends commands.barrierData
        where ends commands.commands
    {
        let frame = ref .frames[.current]
        commands.setPipeline(.pipelines[1])
        .recordLateStep(commands, constants, .Phase, 0, OneGroup)
        .recordLateStep(commands, constants, .Test, 0, QueueArgs)
        for _ in .levels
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
    mtd const recordLateStep(commands: *CommandList, constants: Shading.ClusterCutPush, step: Shading.ClusterCutStep, argument: u32, arguments: u64)
        where ends commands.barrierData
        where ends commands.commands
    {
        .barrierSteps(commands)
        var stepped = constants
        stepped.step = cast(u32, step) | Shading.ClusterCutPush.SecondPhase | (argument << 8)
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
    // over the queue the steps before filled ([[Shading.ClusterCutStep]]); then the copy of the wanted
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
        for _ in .levels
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
        // gives way to the second phase's and prepares its dispatch over the listed tests.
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
        .recordStep(commands, .Descend, 0, OneGroup, Shading.ClusterCutPush.Descent)
        .recordStep(commands, .Requeue, 0, QueueArgs, Shading.ClusterCutPush.Descent)
        for _ in .levels
        {
            .recordStep(commands, .WaveArgs, 0, OneGroup, Shading.ClusterCutPush.Descent)
            .recordStep(commands, .Expand, 0, WaveArgs, Shading.ClusterCutPush.Descent)
        }

        .recordStep(commands, .DescendArgs, 0, OneGroup, Shading.ClusterCutPush.Descent)
        for level in .levels
        {
            .recordStep(commands, .Raise, level, QueueArgs, Shading.ClusterCutPush.Descent)
        }

        .recordStep(commands, .Resident, 0, QueueArgs, Shading.ClusterCutPush.Descent)
        if .resident
        {
            for pass in ResidencyPasses
            {
                .recordStep(commands, .PassArgs, pass == 0 ? 1 : 0, OneGroup, Shading.ClusterCutPush.Descent)
                .recordStep(commands, .Remove, 0, PassArgs, Shading.ClusterCutPush.Descent)
            }

            .recordStep(commands, .ViewArgs, 0, OneGroup, Shading.ClusterCutPush.Descent)
            .recordStep(commands, .Converge, 0, ConvergeArgs, Shading.ClusterCutPush.Descent)
        }

        .recordStep(commands, .Emit, 0, QueueArgs, Shading.ClusterCutPush.Descent)
        .recordStep(commands, .Gate, 1, SetupArgs)
        .recordStep(commands, .QueueArgs, 0, OneGroup)
    }

    // Records step `step` of the cut with argument `argument`, once what the steps before wrote is
    // visible: one workgroup with `OneGroup`, an indirect dispatch whose arguments lie at word
    // `arguments` of the work block otherwise. `marks` marks a step of the descent.
    mtd const recordStep(commands: *CommandList, step: Shading.ClusterCutStep, argument: u32, arguments: u64, marks = 0_u32)
        where ends commands.barrierData
        where ends commands.commands
    {
        let output  = .frames[.current].output
        var barrier = Barrier.ofBuffer(output, .ShaderWrite, .ShaderWrite)
        barrier.beforeStages = .Compute
        barrier.afterStages  = .Compute
        commands.barrier(barrier)

        if step == .Gate and argument != 0 and .classicActive
        {
            barrier = Barrier.ofBuffer(.classicHistory, .ShaderWrite, .ShaderWrite)
            barrier.beforeStages = .Compute
            barrier.afterStages  = .Compute
            commands.barrier(barrier)
        }

        var constants = .constants
        constants.step = cast(u32, step) | marks | (argument << 8)
        .dispatchStep(commands, constants, arguments)
    }

    // Dispatches a step with `constants`: one workgroup with `OneGroup`, an indirect dispatch
    // whose arguments lie at word `arguments` of the work block otherwise.
    mtd const dispatchStep(commands: *CommandList, constants: Shading.ClusterCutPush, arguments: u64)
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
        let views = cast([*] const Shading.CutView, .frames[.current].viewData.buffer)
        return views[view].values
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
        .demand.clear()
        .pipelines[0] = {}
        .pipelines[1] = {}
        .pipelines[2] = {}
        .constants    = {}
        .releaseVisibility(device)
        .releaseClassicHistory(device)
    }
}

impl ClusterCutFrame
{
    const SpareFrames = 32_u32     // Frames in a row that must leave a cut buffer half empty before it shrinks.

    mtd clearFeedback()
    {
        .pending.clear()
        .casters.clear()
        .feedbackViews   = 0
        .feedbackCasters = 0
        .feedbackDemand  = 0
    }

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

    // Counts one more frame whose cut takes `words` words, and reports whether the cut buffer has
    // been large and less than half used, its tail included, for `SpareFrames` frames in a row.
    mtd sparesOutput(words: u64)->bool
    {
        let used  = words + .tailWords
        let large = .outputCapacity > GpuCullBuffer.GrowthWords * 2 and .outputCapacity / 2 > used
        .outputSpare = large ? .outputSpare + 1 : 0
        return .outputSpare >= SpareFrames
    }

    mtd releaseOutput(device: IDevice)
    {
        .outputSpare = 0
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
// clusters ([[ClusterSeeding]]), the instances of one draw of its indices with the primitive's
// shadow pipeline.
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

impl ShadowClusterBucket
{
    // Whether one command draws every caster of the bucket, its instances ([[ClusterCutBucket]]).
    mtd const isInstanced()->bool => .count == .arguments + 1

    // A compact instance run holds one indexed command and two parallel
    // arrays, the draw slots and the corresponding caster offsets.
    mtd const binWords()->u64
    {
        let count = cast(u64, .capacity)
        if .meshPipeline != PipelineCache.Missing
        {
            return 4 + count
        }

        return .isInstanced() ? 5 + count * 2 : 4 + count * 5
    }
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
// shadow casters, and draws the classic level from buckets of the cut ([[Shading.CutPrimitive]]).
//
// The clusters a view that draws needs to stream come from the GPU too: the cut raises each
// cluster [[MeshClusterDag.demand]] lists to the value of its group, across the views, and the CPU
// adds what it reads back to the plan that follows while the sample still matches its view,
// a few frames after the draw. Draws the cut only measures, deformed instances and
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
               features.maxPushConstantBytes >= #sizeof(Shading.ClusterCutPush)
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

        streaming.prepareCutBounds = true
        let tables = ref .clusterTables
        var placements: Array!{ClusterPlacement}
        if tables.revision != streaming.clusterRevision or tables.meshes.count != streaming.meshes.count
        {
            if not try tables.appendHeaders(.device, streaming)
            {
                var dags: Array!{*const MeshClusterDag}
                for ref mesh in streaming.meshes
                {
                    mesh.clusters.prepareCutIndexBounds()
                    dags.add(ref mesh.clusters)
                }

                try tables.build(.device, dags.toSlice())
                for ref mesh, number in streaming.meshes where not mesh.clusters.isEmpty()
                {
                    tables.setPageResidency(cast(u32, number), ref mesh.clusters, ref placements)
                }
            }

            tables.revision = streaming.clusterRevision
        }

        for number in tables.pendingResidency
        {
            tables.setPageResidency(number, ref streaming.meshes[number].clusters, ref placements)
            tables.meshes[number].residencyPending = false
        }

        tables.pendingResidency.clear()
        try tables.upload(.device)
        streaming.newClusterHeaders.clear()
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

        // The CPU leaves out a mesh only when every primitive has a classic bucket or a seed.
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
        var restored: Array!{bool}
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
                        for mirror in 2_u32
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
                    if world.still and not world.stillBlocks.isEmpty()
                    {
                        if restored.isEmpty()
                        {
                            restored.resize(.meshFirst.count - 1)
                        }

                        restored[mesh] = true
                    }
                }
            }
        }

        if skips[0].isEmpty() and skips[1].isEmpty()
        {
            return
        }

        // A missing root or pipeline often concerns only one mesh. Avoid
        // revisiting every placement of a still scene for its fallback.
        if not restored.isEmpty()
        {
            for ref block in world.stillBlocks
            {
                if (block.mesh != NoMesh and not restored[block.mesh]) or frame.planes.classify(block.box) == .Outside
                {
                    continue
                }

                for slot in block.first until block.end where not world.isDeformed(slot) and world.cellFades[slot] == 0
                {
                    let skip = ref skips[world.mirrored[slot] ? 1 : 0]
                    if not skip.isEmpty()
                    {
                        world.cullSlot(frame.planes, slot, ref .drawItems, skip.toSlice())
                    }
                }
            }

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
    // and of every instance when the frame does not cull on the GPU. The queued views share the
    // room of a pool of gated values ([[GpuClusterCut.gatedPoolLimit]]): the next ones draw their
    // classic level.
    mtd queueClusterCut(world: *const RenderWorld, item: DrawItem, viewProjection: Matrix4x4, meshIndex: u32, scale: f32)->bool
    {
        .gpuCulling.cpuClusterDraws += 1
        let streaming = unwrap .meshStreaming
        let streamed  = ref streaming.meshes[meshIndex]
        if streamed.clusters.isEmpty() or
           not streamed.pack or
           streamed.clustersFailed or
           .materials[.primitives[item.primitive].material].transparent
        {
            return false
        }

        let dag = ref streamed.clusters
        // While a root loads, most draws of a large scene stop here: decide it before any matrix.
        if dag.groups[dag.root()].poolBytes + streamed.levels.back().bytes > .meshMemoryBudget or
           not .clusterTables.isResident(meshIndex, dag.root()) or
           not .gpuCulling.reserveClusterView(dag.groups.count, dag.clusters.count, GpuClusterCut.gatedPoolLimit(.deviceMemory))
        {
            return false
        }

        let transform = world.transforms[item.instance]
        let view      = MeshClusterView{frustum: clusterFrustum(transform, viewProjection, dag.groups[dag.root()].reach, world.windReach(item.instance), padInShader: true),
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

        let culling = ref .gpuCulling
        let draws   = culling.gate.draws(world, item, 0)

        var cut = Shading.CutView.of(view, meshIndex)
        cut.flags |= draws ? Shading.CutView.Draw : Shading.CutView.Measure
        cut.slot  = item.instance
        if draws and
           not world.singular[item.instance] and
           not (ShaderKey{.primitives[item.primitive].key}).has(ShaderKey.DoubleSidedBit)
        {
            cut.flags |= Shading.CutView.Cone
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
    // Every caster comes here in a frame that cannot seed them, as while a shadow pipeline builds:
    // past the room of the queued views, which [[queueClusterCut]] shares, they draw classic levels.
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
           .materials[.primitives[item.primitive].material].transparent
        {
            return false
        }

        let dag = ref streamed.clusters
        // While a root loads, most draws of a large scene stop here: decide it before any matrix.
        if dag.groups[dag.root()].poolBytes + streamed.levels.back().bytes > .meshMemoryBudget or
           not .clusterTables.isResident(meshIndex, dag.root()) or
           not .gpuCulling.reserveClusterView(dag.groups.count, dag.clusters.count, GpuClusterCut.gatedPoolLimit(.deviceMemory))
        {
            return false
        }

        let transform = world.transforms[item.instance]
        let texels    = shadowTexels(view)
        let cut       = MeshClusterView{frustum: clusterFrustum(transform, view.viewProjection, dag.groups[dag.root()].reach, world.windReach(item.instance), padInShader: true),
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

        let entry   = ClusterCutItem{item, false, cast(u64, streamed.levels[classic].indexCount) * 2 / 3, cast(u32, index), pipeline, view.key}
        let culling = ref .gpuCulling
        let key     = entry.gateKey()
        let draws   = culling.gate.draws(world, item, key.view)

        var record = Shading.CutView.of(cut, meshIndex)
        record.flags |= draws ? Shading.CutView.Draw : Shading.CutView.Measure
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
    mtd cameraGateOf(counts: [..] const u32, mesh, primitive: u32, screenSpace: bool)->ClusterCameraGate fail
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

        for mirrored in 2_u32
        {
            let at = cast(u64, mesh) * 2 + mirrored
            result.slots[mirrored] = at < counts.count ? counts[at] : 0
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

    // Appends to `words` the gate of primitive `primitive` ([[Shading.CutGate]]), then its classic levels: its first classic bucket in a
    // view's classic run `classicFirst`, its feedback `feedback` among the feedback of the frame's gated primitives, the room `room` of
    // each of its cluster buckets in a view, its place `ordinal` among the primitives of its runs, and its local box in `world`.
    //
    // A primitive has a gate for its casters and one for the camera's views ([[Shading.CutPrimitive.gates]]).
    // Each seeded caster of the primitive measures with it the classic level within its error, as
    // [[shadowMeshClusters]] does, and each seeded instance in the camera the classic level
    // within the camera's error, as [[measureMeshClusters]] does. Either draws that level
    // instead of its clusters, the coarser of it and the finest resident one, when its wanted cut
    // draws more than two thirds of that level's indices or its run of buckets, or the pool of the
    // values of its views, has no room for its clusters (see `shaders/clustercut.swg`). An instance
    // that finds no seed chooses among resident levels by the same camera error.
    //
    // Each gate has a feedback ([[Shading.CutFeedback]]), read back after the wanted indices of the views. A bit of its masks for the
    // same level of two lights is conservative.
    mtd const addGateRecord(world: *const RenderWorld, words: *Array!{u32}, primitive, classicFirst, feedback, room, ordinal: u32, camera = false)
        where ends words
    {
        let streaming = unwrap .meshStreaming
        let gpu       = ref .primitives[primitive]
        let levels    = streaming.meshes[streaming.byPrimitive[primitive]].levels.toSlice()
        let box       = world.primitiveBoxes[primitive]
        let distant = camera and gpu.levelCount and .meshLevels[gpu.levelFirst + gpu.levelCount - 1].distantCount != 0
        let extra = distant ? 1_u32 : 0_u32
        let gate      = Shading.CutGate{levels: cast(u32, levels.count) + extra, resident: gpu.levelResident, classic: classicFirst + extra,
                                        feedback: feedback * cast(u32, GpuClusterCut.FeedbackWords), room: room, ordinal: ordinal,
                                        center: numbersOf(box.center), extent: numbersOf(box.extent)}
        words.add(wordsOf(ref gate))
        for level, number in levels
        {
            let drawn  = ref .meshLevels[gpu.levelFirst + number]
            let record = Shading.CutLevel{error: level.error, measure: level.indexCount, indices: drawn.indexCount, first: drawn.firstIndex}
            words.add(wordsOf(ref record))
        }

        if distant
        {
            let base = ref .meshLevels[gpu.levelFirst + gpu.levelCount - 1]
            let record = Shading.CutLevel{error: base.distantError, measure: base.distantCount, indices: base.distantCount, first: base.indexCount}
            words.add(wordsOf(ref record))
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
    mtd prepareClusterDraws(world: *const RenderWorld, frame: *const CameraFrame, slot: u32, screenSpace: bool, history: bool, counts: [..] const u32) fail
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
                    culling.gate.keep(world, entry, words[GpuClusterCut.HeaderWords + index] <= entry.limit)
                }

                culling.gate.endFeedback()

                .readSeedFeedback(last, words[0 until GpuClusterCut.HeaderWords], words[casters until demand])
                if last.feedbackDemand and not last.demandRead and last.demandRevision == .clusterTables.revision and
                   culling.demandView.matches(ref last.demandView)
                {
                    cut.demand.clear()
                    .readClusterDemand(ref cut.demand, words[demand until words.count], last.demandActivity)
                    cut.demandView     = last.demandView
                    cut.demandRevision = last.demandRevision
                }
            }

            last.clearFeedback()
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
        // its seeds, which the cut then drops ([[Shading.CutNone]]).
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
        // pool, each with room for the placements' resident pages in that chunk.
        let chunks = cast(u32, .clusterPages.chunks.count)
        var runs:       HashTable!{u64, u32}
        var firsts:     Array!{u32}
        var capacities: Array!{u64}
        var placements: Array!{u64}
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
                placements.add(0)
                heads.add(entry)
            }

            capacities[run] += .clusterTables.meshes[culling.clusterViews[index].mesh].clusterCount
            placements[run] += 1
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

                    let gate = try .cameraGateOf(counts, cast(u32, mesh), primitive, screenSpace)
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
                    for mirrored in 2_u32
                    {
                        let at    = cast(u64, mesh) * 2 + mirrored
                        let slots = cast(u64, at < counts.count ? counts[at] : 0)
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
                            placements.add(0)
                            heads.add({item: {primitive: primitive}, mirrored: mirrored == 1})
                        }

                        let every = slots * clusters
                        capacities[run] += gated ? Math.min(every, cameraGates[gated.value].room) : every
                        placements[run] += slots
                    }
                }
            }
        }

        let taskCapacity = meshTaskCapacity(.device)
        let drawLimit    = GpuCullBuffer.wordLimit(.device) / (GpuClusterCut.ArgumentWords + 2)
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
                if not gpu.indexCount
                {
                    streaming.noteCameraBase(head.item.primitive, false)
                }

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

            // A placement can draw a page only once. The limit the gate measured
            // still bounds the whole run, and the resident pages bound each chunk.
            let pages = .clusterTables.chunkPages[streaming.byPrimitive[head.item.primitive]].toSlice()
            firsts[run] = cast(u32, buckets.count)
            var drawable = false
            for chunk in chunks
            {
                let valid = chunk < pages.count and .clusterPages.chunks[chunk].words.isValid()
                let capacity = valid ? Math.min(capacities[run], placements[run] * pages[chunk]) : 0
                buckets.add({draws: {capacity: try clusterBucketCapacity(capacity, drawLimit)}})
                if capacity
                {
                    drawable = true
                    let storage  = .clusterPages.chunks[chunk].storage
                    let resolved = resolve != PipelineCache.Missing and storage.isValid() ? resolve : PipelineCache.Missing
                    let meshBuffers: [3] u32 = [storage.index, 0, 0]

                    culling.buckets.add(CullBucket{primitive: head.item.primitive, depth: depth, shading: shading, gbuffer: gbuffer, chunk: chunk,
                                                   visibility: visibility, resolve: resolved,
                                                   meshDepth: meshDepth, meshShading: meshShading, meshGBuffer: meshGBuffer,
                                                   meshVisibility: meshVisibility, meshBuffers: meshBuffers})
                }
            }

            if not gpu.indexCount
            {
                streaming.noteCameraBase(head.item.primitive, drawable)
            }
        }

        // Then the classic levels of the gated primitives: a bucket for each level and mirroring,
        // with room for each instance that places the primitive so, drawn with its pipelines of
        // the camera as a CPU draw of the level is ([[ClusterSeeding]]).
        var classicFirsts: HashTable!{u64, u32}
        for gate in cameraGates
        {
            let gpu = ref .primitives[gate.primitive]
            for mirrored in 2_u32 where gate.slots[mirrored]
            {
                let pipelines = gate.pipelines[mirrored]
                classicFirsts.add(cast(u64, gate.primitive) * 2 + mirrored, cast(u32, buckets.count))
                let base = gpu.levelFirst + gpu.levelCount - 1
                let extra = .meshLevels[base].distantCount ? 1_u32 : 0_u32
                for level in gpu.levelCount + extra
                {
                    let entry    = gpu.levelFirst + level
                    let resident = level >= gpu.levelResident and .meshLevels[entry].indices.isValid()
                    buckets.add({draws: {capacity: resident ? cast(u32, gate.slots[mirrored]) : 0}, instanced: true, cameraInstances: true})
                    if resident
                    {
                        let resolve = pipelines.resolve != PipelineCache.Missing and .visibilityStorage(gpu, entry) ? pipelines.resolve : PipelineCache.Missing
                        culling.buckets.add(CullBucket{primitive: gate.primitive, seededClassic: true, depth: pipelines.depth, shading: pipelines.shading, gbuffer: pipelines.gbuffer,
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
                view.flags  = (view.flags & ~Shading.CutView.Draw) | Shading.CutView.Measure
                view.bucket = 0
            }
            else
            {
                view.bucket = first
            }
        }

        // With occlusion, the second lists of the buckets follow the first ones, of the same
        // capacities.
        let first = buckets.count
        var occlusion: ClusterOcclusion
        if .occludesFor(screenSpace, frame.samples)
        {
            for index in first
            {
                buckets.add({draws: {capacity: buckets[index].instanced ? 0 : buckets[index].capacity}})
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
        placements.clear()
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
                placements.add(0)
                heads.add(entry)
            }

            capacities[run] += .clusterTables.meshes[culling.clusterViews[index].mesh].clusterCount
            placements[run] += 1
            culling.clusterViews[index].bucket = run
        }

        for head, run in heads
        {
            let pages = .clusterTables.chunkPages[streaming.byPrimitive[head.item.primitive]].toSlice()
            for chunk in chunks
            {
                let valid    = chunk < pages.count and .clusterPages.chunks[chunk].words.isValid()
                let capacity = valid ? placements[run] * pages[chunk] : 0
                buckets.add({draws: {capacity: try clusterBucketCapacity(capacity, drawLimit)}})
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

            // Opaque casters can share a run, while each keeps its own gate. Sum
            // their bounds for each chunk once, then use that layout in every view.
            var shadowRoom: Array!{u32}
            shadowRoom.resize(shadowCasters.count * chunks)
            for caster in shadowCasters
            {
                let pages = .clusterTables.chunkPages[streaming.byPrimitive[caster.primitive]].toSlice()
                let base  = cast(u64, caster.run) * chunks
                for count, chunk in pages where count and chunk < chunks and .clusterPages.chunks[chunk].words.isValid()
                {
                    shadowRoom[base + chunk] += cast(u32, Math.min(caster.room, caster.slots * count))
                }
            }

            for _ in shadowViews.count
            {
                for capacity in shadowRoom
                {
                    buckets.add({draws: {capacity: try clusterBucketCapacity(capacity, drawLimit)}})
                }

                // A classic level drawn from the GPU must be on it.
                for caster in shadowCasters
                {
                    let gpu = ref .primitives[caster.primitive]
                    for level in gpu.levelCount
                    {
                        let resident = level >= gpu.levelResident and .meshLevels[gpu.levelFirst + level].indices.isValid()
                        buckets.add({draws: {capacity: resident ? cast(u32, caster.slots) : 0}, instanced: true})
                    }
                }
            }
        }

        // The seeding of each primitive, with its buckets, and what its instances may take.
        var seeds = ClusterSeeding{drawTable: table.binding(), cullTable: table.cullBinding()}
        var shadowRecords: Array!{Shading.CutShadow}
        var gateWords:     Array!{u32}
        var feedback:      Array!{ClusterCasterFeedback}
        if seeding
        {
            culling.seeds.resize(.primitives.count)
            var visibility: Array!{u32}
            visibility.resize(.meshFirst.count - 1)
            seeds.slots = world.slotCount()
            seeds.visibilityLimit = GpuClusterCut.visibilityLimit(.deviceMemory)
            let poolLimit = GpuClusterCut.gatedPoolLimit(.deviceMemory)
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
                    record.classicSlot = primitive - .meshFirst[mesh]
                    if gated and .primitives[primitive].levelCount
                    {
                        seeds.classicStride = Math.max(seeds.classicStride, record.classicSlot + 1)
                    }

                    record.flags      = ShaderKey{.primitives[primitive].key}.has(ShaderKey.DoubleSidedBit) ? 0 : Shading.CutView.Cone
                    visibility[mesh]  += cast(u32, GpuClusterCut.VisibilityHeader) + (entry.clusterCount + 31) / 32 + (entry.groupCount + 31) / 32
                    for mirrored in 2_u32
                    {
                        record.buckets[mirrored] = Shading.CutNone
                        let at    = cast(u64, mesh) * 2 + mirrored
                        let slots = cast(u64, at < counts.count ? counts[at] : 0)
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
                record.shadow   = caster.run * chunks
                record.gates[0] = cast(u32, gateWords.count)
                if record.mesh != Shading.CutNone
                {
                    seeds.seeds     += slots
                    casterPool      += slots * cast(u64, entry.groupCount) * GpuClusterCut.ViewGroupWords
                    startPool       += cast(u64, culling.startCasters) * shadowViews.count * cast(u64, entry.groupCount) * GpuClusterCut.ViewGroupWords
                }

                .addGateRecord(world, ref gateWords, caster.primitive, caster.classicFirst, cast(u32, index), caster.room, cast(u32, index))
                let mesh = ref streaming.meshes[streaming.byPrimitive[caster.primitive]]
                feedback.add({caster.primitive, caster.room, false, mesh.clusters.residency, .primitives[caster.primitive].levelResident, .shadows.virtual.hasLights()})
            }

            if shadowCasters.count and shadowViews.count
            {
                seeds.runs = shadowViews.count * shadowCasters.count
                seeds.casterPoolWords = Math.min(culling.casterPool.ofShare(casterPool, startPool), poolLimit)
                seeds.casterPoolFull  = casterPool
            }

            // The gate of the camera's views of each gated primitive, after those of the casters,
            // with its classic buckets and a run of cluster buckets per mirroring.
            let casterFeedback = cast(u32, feedback.count)
            for gate, ordinal in cameraGates
            {
                let record = ref culling.seeds[gate.primitive]
                record.gates[1] = cast(u32, gateWords.count)
                for mirrored in 2_u32
                {
                    if let found = classicFirsts.tryFind(cast(u64, gate.primitive) * 2 + mirrored)
                    {
                        record.classic[mirrored] = found.value
                    }
                }

                let room = cast(u32, Math.min(gate.room, cast(u64, Swag.U32.Max - 1)))
                .addGateRecord(world, ref gateWords, gate.primitive, 0, casterFeedback + cast(u32, ordinal), room, cast(u32, ordinal), camera: true)
                feedback.add({gate.primitive, room, true})
            }

            seeds.cameraRuns    = cameraGates.count * 2
            seeds.feedbackWords = feedback.count * GpuClusterCut.FeedbackWords

            // The seeds and the camera's values of the gated views, where an instance short of
            // them draws a classic level, are bounded by the share of them earlier frames asked
            // for. Those of a primitive that is not gated follow, with room for every instance:
            // the gated views cannot take them ([[ClusterSeeding.gatedSeeds]]). The same limits hold
            // for them: while the classic pipelines of a forest build, most of its instances wait
            // for a frame that gates them, rather than ask for gigabytes.
            seeds.seedsFull  = seeds.seeds
            seeds.poolFull   = seeds.poolWords
            seeds.gatedSeeds = Math.min(culling.seedRoom.ofShare(seeds.seeds), GpuClusterCut.gatedSeedLimit(.deviceMemory))
            seeds.gatedPool  = Math.min(culling.cameraPool.ofShare(seeds.poolWords), poolLimit)
            seeds.seeds      = seeds.gatedSeeds + Math.min(ungatedSeeds, GpuClusterCut.gatedSeedLimit(.deviceMemory))
            seeds.poolWords  = seeds.gatedPool + Math.min(ungatedPool, poolLimit)

            let viewBuckets = shadowCasters.count * cast(u64, chunks) + classicLevels
            for index, ordinal in shadowViews where shadowCasters.count
            {
                let view   = ref .shadows.views[index]
                let texels = shadowTexels(view)
                let first  = shadowSeedFirst + ordinal * viewBuckets
                shadowRecords.add({toClip: numbersOf(view.viewProjection), depth: numbersOf(texels.depth), pixels: texels.pixels, error: .clusterShadowError(view),
                                   classicError: .meshShadowError,
                                   levelBit: view.paged ? 1_u32 << cast(u32, (view.key >> 56) & 15) : 0,
                                   bucket: cast(u32, first),
                                   classic: cast(u32, first + shadowCasters.count * cast(u64, chunks)),
                                   runs: cast(u32, ordinal * shadowCasters.count)})
            }

            seeds.primitives = culling.seeds.toSlice()
            seeds.shadows    = shadowRecords.toSlice()
            seeds.gates      = gateWords.toSlice()

            // The normal cut tests individual clusters. When its history cannot fit, retest
            // gated instances against the first G-buffer and draw survivors at a resident level.
            if screenSpace and occlusion.occludes and
               not GpuClusterCut.visibilityFits(0, seeds.slots, seeds.slotWords, Math.min(seeds.visibilityLimit, GpuCullBuffer.wordLimit(.device)))
            {
                occlusion.lateClassic = true
                for index in first where buckets[index].instanced
                {
                    buckets[first + index] = buckets[index]
                }
            }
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
                                       error: streaming.levelError,
                                       hysteresis: .levelFades.hysteresis}
        try cut.prepare(.device, ref .clusterTables, slot, culling.clusterViews.toSlice(), buckets.toSlice(), occlusion, seeds, camera)
        let occludes = cut.constants.occlusion != 0
        swap(ref cut.frames[slot].casters, ref feedback)
        cut.frames[slot].demandActivity = streaming.clusterActivity
        cut.frames[slot].demandView     = culling.demandView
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
                drawn.secondArguments  = second.capacity ? second.commands : 0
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
            let slot = entry.item.instance
            pending.add({entry.gateKey(), entry.limit, slot, world.generations[slot]})
            if entry.shadow == ClusterCutItem.NoShadow and culling.clusterViews[index].flags & Shading.CutView.Draw
            {
                culling.demanding.add(entry.item.id(), true)
            }
        }

        culling.entries  = cast(u32, entries)
        culling.clusters = true
        culling.occludes = occludes
        culling.seeded   = seeding
    }

    private func clusterBucketCapacity(draws, limit: u64)->u32 fail
    {
        if draws > limit
        {
            fail Errors.OverflowError{"a cluster bucket exceeds the storage binding"}
        }

        return cast(u32, draws)
    }

    // Reads the feedback `words` of the gated primitives of the cut of frame `last`, casters then
    // camera views ([[GpuClusterCut.FeedbackWords]]), and the counters of its `header`: the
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
        // Seeds or a pool at their limit give all they can: what does not fit there is no shortage
        // to repair, and drawing the shadows again would find the same room.
        let seedLimit = GpuClusterCut.gatedSeedLimit(.deviceMemory)
        let unseeded  = last.gatedSeeds >= seedLimit ? 0 : header[GpuClusterCut.UnseededWord]
        culling.overflowSeeds = unseeded & ~GpuClusterCut.ShadowFallback
        if last.casters.count * GpuClusterCut.FeedbackWords != words.count
        {
            return
        }

        let poolLimit   = GpuClusterCut.gatedPoolLimit(.deviceMemory)
        let castersFull = last.gatedSeeds >= seedLimit or last.casterPoolWords >= poolLimit
        func asked(words: u32, given, limit: u64)->u64 => given >= limit ? Math.min(words, limit) : words
        var shortSeeds, shortCamera, shortShadow = false
        if last.seedsFull
        {
            shortSeeds  = culling.seedRoom.observeShare(asked(header[GpuClusterCut.SeedsWord], last.gatedSeeds, seedLimit), last.gatedSeeds, last.seedsFull)
            shortCamera = culling.cameraPool.observeShare(asked(header[GpuClusterCut.CameraPoolWord], last.gatedPool, poolLimit), last.gatedPool, last.poolFull)
        }

        if last.casterPoolFull and (not last.retainsShadows or header[GpuClusterCut.CasterPoolWord] > last.casterPoolWords)
        {
            shortShadow = culling.casterPool.observeShare(asked(header[GpuClusterCut.CasterPoolWord], last.casterPoolWords, poolLimit), last.casterPoolWords, last.casterPoolFull)
        }

        let reports   = Swag.makeSlice(cast([*] const Shading.CutFeedback, words.buffer), last.casters.count)
        let streaming = .meshStreaming
        for caster, index in last.casters
        {
            // A room never shrinks below every cluster of one instance, so that each run of
            // buckets holds a draw.
            let feedback = reports[index]
            var clusters = 1_u64
            if streaming and
               caster.primitive < streaming.byPrimitive.count and
               streaming.byPrimitive[caster.primitive] != MeshStreaming.NotStreamed
            {
                clusters = streaming.meshes[streaming.byPrimitive[caster.primitive]].clusters.clusters.count
            }

            if caster.camera
            {
                culling.classicCameras  += feedback.classic
                culling.overflowCameras += feedback.overflow
                shortCamera = culling.cameraRoom(caster.primitive).observe(feedback.run, caster.room, clusters) or shortCamera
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
                        if held.observeClusterFeedback(caster.stamp, feedback.lacksClusters)
                        {
                            .shadows.virtual.repeatedFeedback += 1
                        }

                        if held.resident < caster.resident
                        {
                            held.dirty |= feedback.lacksLevels
                        }
                        else
                        {
                            held.classic |= feedback.lacksLevels
                        }
                    }
                }

                // Casters that lack only seeds or values, both at their limit, keep the classic
                // level they drew: their pages drawn again would find the same room.
                culling.classicCasters += feedback.classic
                if feedback.overflow and (feedback.run > caster.room or not castersFull)
                {
                    culling.overflowCasters += feedback.overflow
                    discard .shadows.virtual.fallbackCasters.add(caster.primitive)
                }

                if not last.retainsShadows or feedback.run > caster.room
                {
                    shortShadow = culling.casterRoom(caster.primitive).observe(feedback.run, caster.room, clusters) or shortShadow
                }
            }

            // A primitive whose levels changed since keeps its demand from the draws to come.
            if not feedback.classic or
               not streaming or
               caster.primitive >= streaming.byPrimitive.count or
               streaming.byPrimitive[caster.primitive] == MeshStreaming.NotStreamed or
               feedback.level > .primitives[caster.primitive].levelCount
            {
                continue
            }

            // The camera's classic instances measure the screen as [[measureMeshDemand]] does.
            .noteDrawnLevel(caster.primitive, .primitives[caster.primitive].levelCount - feedback.level)
            let streamed = ref streaming.meshes[streaming.byPrimitive[caster.primitive]]
            if caster.camera
            {
                streamed.scale = Math.max(streamed.scale, cast #bit (f32, feedback.texels))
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
                streamed.noteCasterDemand(cast #bit (f32, feedback.texels), streaming.plans, caster.paged)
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

    // The cluster cut and its occlusion pass run on the graphics queue. Service can
    // consume their feedback without waiting for a future frame to recycle the slot.
    mtd recordClusterDemandSubmission(ticket: SubmitTicket)
    {
        let culling = ref .gpuCulling
        if let streaming = .meshStreaming where culling.cutDeclared
        {
            let cut   = ref culling.cut
            let frame = ref cut.frames[cut.current]
            if frame.feedbackDemand
            {
                frame.demandBatch  = streaming.plans
                frame.demandTicket = ticket
            }
        }
    }

    // Checks the last camera batch while no frame can be writing its state. Pending native
    // submissions keep service awake without making the device thread wait for readback.
    mtd collectLastClusterDemand()->bool fail
    {
        if let streaming = .meshStreaming where streaming.hasClusters and streaming.plans
        {
            if .device is VulkanDevice as device
            {
                var waiting = try .collectClusterDemand(device, streaming, ref .viewState.gpuCulling)
                for view in .views where view.state
                {
                    let pending = try .collectClusterDemand(device, streaming, ref view.state!.gpuCulling)
                    waiting = waiting or pending
                }

                return waiting
            }
        }

        return false
    }

    private mtd collectClusterDemand(device: *VulkanDevice, streaming: *MeshStreaming, culling: *GpuCulling)->bool fail
    {
        let cut = ref culling.cut
        if cut.current >= cut.frames.count
        {
            return false
        }

        let frame = ref cut.frames[cut.current]
        if not frame.feedbackDemand or not frame.demandTicket.isValid() or frame.demandRead or frame.demandBatch != streaming.plans or
           frame.demandRevision != .clusterTables.revision or frame.demandActivity != streaming.clusterActivity or
           not culling.demandView.matches(ref frame.demandView)
        {
            return false
        }

        if not (try device.pollTicket(frame.demandTicket))
        {
            return true
        }

        let words = try cut.feedback(device, cut.current)
        let first = cast(u64, GpuClusterCut.HeaderWords) + frame.feedbackViews + frame.feedbackCasters
        frame.demandRead = true
        if words.count == first + frame.feedbackDemand
        {
            let previous = cut.demand.count
            .readClusterDemand(ref cut.demand, words[first to], frame.demandActivity)
            if cut.demand.count != previous
            {
                streaming.addClusterDemand(cut.demand.toSlice()[previous to])
                cut.demand.resize(previous)
                streaming.clusterFeedbackPending = true
            }
        }

        return false
    }

    // Decodes the clusters a frame's cuts needed, `words` holding the
    // value each needs for every cluster of every mesh of the tables, in order
    // ([[GpuClusterCut.feedback]]), as [[measureMeshClusters]] would for the same views.
    private mtd readClusterDemand(demands: *Array!{MeshClusterDemand}, words: [..] const u32, activity: u64)
        where ends demands
    {
        let streaming = .meshStreaming
        if not streaming or
           activity != streaming.clusterActivity or
           .clusterTables.revision != streaming.clusterRevision or
           .clusterTables.meshes.count != streaming.meshes.count
        {
            return
        }

        var base = 0_u64
        for mesh, number in .clusterTables.meshes
        {
            let streamed = ref streaming.meshes[number]
            if streamed.stage == .Dormant
            {
                base += mesh.clusterCount
                continue
            }

            for cluster in mesh.clusterCount where words[base + cluster]
            {
                let value = cast #bit (f32, words[base + cluster])
                demands.add({cast(u32, number), cast(u32, cluster), Math.min(value, MeshClusterDag.RootPriority) * streamed.priority})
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

        if culling.cut.classicActive
        {
            let levels = graph.importBuffer("classic camera levels", culling.cut.classicHistory)
            graph.read(pass, levels)
            graph.write(pass, levels)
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
