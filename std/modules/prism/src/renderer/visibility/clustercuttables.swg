#global internal

using Core, Core.Math, Core.Math.Geometry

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
    pipelines:      [ClusterCutTables.ModeCount] PipelineHandle     // The reset, the occlusion test, then the steps of the cut.
}

impl ClusterCutTables
{
    // Words of a mesh header, a group record and a cluster record in the tables.
    const MeshWords    = 8_u32
    const GroupWords   = 22_u32
    const ClusterWords = Shading.ClusterWords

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
        // The adaptive cut measures the smaller of error and sample spacing.
        // Unlike error alone this value need not grow toward the root. Carry
        // the maximum over the subtree so the traversal can safely stop.
        var reachErrors: Array!{f32}
        reachErrors.resize(groupCount)
        for group, index in dag.groups
        {
            reachErrors[index] = Math.min(group.error, group.spacing)
        }
        var levelCount = groupCount ? 1_u32 : 0
        for cluster in dag.clusters where cluster.source != MeshPageCook.NoGroup
        {
            reachErrors[cluster.group] = Math.max(reachErrors[cluster.group], reachErrors[cluster.source])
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

        var errorTo, reachTo: f32
        for group, index in dag.groups
        {
            let bounds = group.bounds
            let reach  = group.reach
            errorTo = Math.max(errorTo, group.error)
            reachTo = Math.max(reachTo, reachErrors[index])
            words.add([cast #bit (u32, bounds.min.x), cast #bit (u32, bounds.min.y), cast #bit (u32, bounds.min.z),
                       cast #bit (u32, bounds.max.x), cast #bit (u32, bounds.max.y), cast #bit (u32, bounds.max.z),
                       cast #bit (u32, group.error), group.firstParent, group.parentCount, levels[index],
                       group.firstChild, group.childCount,
                       cast #bit (u32, reach.min.x), cast #bit (u32, reach.min.y), cast #bit (u32, reach.min.z),
                       cast #bit (u32, reach.max.x), cast #bit (u32, reach.max.y), cast #bit (u32, reach.max.z),
                       cast #bit (u32, group.spacing), cast #bit (u32, reachErrors[index]),
                       cast #bit (u32, errorTo), cast #bit (u32, reachTo)])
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

            topology  += dag.groups.count * GroupWords + dag.parents.count + dag.clusters.count * ClusterWords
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

    // The reset, the occlusion test, then the steps of the cut ([[modeOf]]).
    const ModeCount = 13
    const ResetMode = 0
    const TestMode  = 1
    private const SwagStages: [ModeCount] StageSource = #run [swagStageOf("resetCut"), swagStageOf("testClusters"), swagStageOf("dispatchSteps"),
                                                              swagStageOf("resolveViews"), swagStageOf("expandGroups"), swagStageOf("raiseGroups"),
                                                              swagStageOf("startResidents"), swagStageOf("removeGroups"), swagStageOf("convergeViews"),
                                                              swagStageOf("emitGroups"), swagStageOf("clearGroups"), swagStageOf("gateViews"), swagStageOf("testGroups")]

    // Returns the pass that runs a step of the cut.
    func modeOf(step: Shading.ClusterCutStep)->u64
    {
        switch step
        {
        case .Setup:            return 3
        case .Expand:           return 4
        case .Raise:            return 5
        case .Resident:         return 6
        case .Remove:           return 7
        case .Converge:         return 8
        case .Emit, .GatedEmit: return 9
        case .Clear:            return 10
        case .Gate:             return 11
        case .Test:             return 12
        default:                return 2
        }
    }

    // Returns the text of a stage of the cut.
    private func swagStageOf(entry: string)->StageSource
    {
        return stageOf(entry, [SwagCommon, SwagCullRecords, Renderer.SwagLod, Renderer.SwagCutRecords, ClusterPagePool.SwagFile, swagFile("clustercut.swg", #include("shaders/clustercut.swg"))])
    }

    // Returns the stage of pass `mode`.
    func shaders(mode: u64)->ShaderSources
    {
        return {compute: SwagStages[mode], name: "clustercut.comp"}
    }

    // The first resident page can arrive mid-frame. Start its compute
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

    mtd const ready()->bool => .pipelines[ModeCount - 1].isValid()

    // Creates the pipelines of the pass, once: the reset, the occlusion test, then the steps of the cut.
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
