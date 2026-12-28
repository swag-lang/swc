#global internal

using Core, Core.Math

// One instance of the top level, as [[RayTracingScene.prepareFrame]] lists it from the instance
// records of a [[RayScene]].
struct RayPlacement
{
    transform: [12] f32     // Rows of the object to world transform, three by four.
    primitive: u32          // Primitive of the scene, whose bottom level the instance places.
}

// The acceleration structures of a [[RayScene]], shared by traced lighting passes on devices
// with ray queries through `shaders/tracerays.swg`.
//
// The bottom levels are built once per upload, one per primitive of the scene, from a copy of its
// vertex positions and of its triangle records in record order: the primitive index of a hit,
// added to the first record of its primitive, is the record the software walk would find. A
// primitive with alpha coverage or a thin shadow filter reports its candidates to the shader. The top
// level holds one instance per instance record of the frame, in the order of the records, with
// the record as its custom index. Changes to the instance table or to the bottom levels force
// a rebuild. [[RayScene.writeFrame]] then names it in the frame
// constants, and `traceClosest` and `traceAny` trace it instead of walking the hierarchies.
//
// A streamed primitive's proxy level of detail ([[RayScene.stage]]) gets a bottom level of its
// own, over its own copy of its positions and triangles, when it enters the traced scene, and
// loses it when it leaves. A background job records and submits streamed Vulkan bottom levels
// and they enter the instance table once the batch's fence has signaled.
//
// Facing is not read from the structures: `traceSurface` finds it from the triangle, so a
// mirrored instance needs no flag. The instance mask lets persistent probes skip the rest pose
// of skinned and morphed instances while the other passes can still trace them.
#[Swag.NoCopy]
struct RayTracingScene
{
    positions:        BufferHandle     // Positions of every vertex of the scene, three floats each.
    indices:          BufferHandle     // Three vertex indices per triangle record, in record order.
    bottoms:          Array!{AccelerationStructureHandle}     // One per primitive, invalid for a primitive without triangles.
    proxyInputs:      Array!{RayProxyInputs}     // Positions and indices of each primitive traced through a proxy; invalid for the others.
    building:         Array!{u32}      // Bottom levels of the initially uploaded scene.
    proxyBuilds:      Array!{RayProxyBuild}
    proxyBuilding:    Array!{RayProxyBuild}
    proxyRecording:   maybe *Gpu.VulkanProxyRecording
    proxyPace:        ProxyBuildPace
    entering:         u64     // Next entry of a traced scene batch still being published.
    pendingProxies:   bool
    placements:       Array!{RayPlacement}     // Instances of the top level of the frame.
    instanceRevision: u64     // Instance table these placements represent.
    geometryRevision: u64     // Published software geometry checked for this instance table.
    incompleteProxies: bool   // A placed software proxy has no native bottom level yet.
    instanceBuffer:   BufferHandle             // An AccelerationInstance per placement.
    top:              AccelerationStructureHandle
    topAddress:       u64      // Device address of the top level.
    preferFastBuild:  bool     // Whether small bottom levels favor build latency.
    cook:             RayAccelerationCook
    capacity:         u32      // Instances the top level and its buffer hold.
    rebuild:          bool     // Whether the next frame builds the top level.
    bottomsPass:      RayTracingScenePass
    topPass:          RayTracingScenePass
}

// The inputs of the bottom level of a primitive traced through a proxy level of detail.
struct RayProxyInputs
{
    positions:      BufferHandle     // Its positions, three floats each.
    indices:        BufferHandle     // Three of its vertex indices per triangle record, in record order.
    pending:        AccelerationStructureHandle
    uploadSequence: u64
}

struct RayProxyBuild
{
    primitive: u32
    bottom:    AccelerationStructureHandle
    positions: BufferHandle
    indices:   BufferHandle
    triangles: u32
    retried:   bool
}

// Queue entries consumed by a batch once recording starts. The retained order of
// the queue is unchanged until then.
struct RayProxyBatch
{
    sample:        Gpu.ProxyBuildSample
    prefixCount:   u64     // Consecutive entries consumed before the first deferred build.
    lookaheadMask: u32     // Consumed entries from the window that starts at that build.
}

// Submissions have a cost per structure as well as a cost that grows with the geometry.
struct ProxyBuildPace
{
    structureNs:    f64
    triangleNs:     f64
    gpuTimed:       bool
    admissionScale: f64 = 1
}

impl ProxyBuildPace
{
    mtd const estimateNs(count, triangles: u64)->f64 => .structureNs * cast(f64, count) + .triangleNs * cast(f64, triangles)

    mtd const admissionNs(budgetNs: f64)->f64 => budgetNs * .admissionScale

    mtd const admits(count, triangles: u64, budgetNs: f64)->bool
    {
        // The first build calibrates the device. An indivisible build can always go alone.
        if count == 1
        {
            return true
        }

        return .structureNs > 0 and .estimateNs(count, triangles) <= .admissionNs(budgetNs)
    }

    mtd observe(sample: Gpu.ProxyBuildSample)
    {
        if sample.elapsedNs <= 0 or
           not sample.count or
           not sample.triangles or
           (.gpuTimed and not sample.gpuTimed)
        {
            return
        }

        let structureNs = sample.elapsedNs * 0.5 / cast(f64, sample.count)
        let triangleNs  = sample.elapsedNs * 0.5 / cast(f64, sample.triangles)
        if not .structureNs or sample.gpuTimed != .gpuTimed
        {
            deref me = {structureNs, triangleNs, sample.gpuTimed}
            return
        }

        // A slower sample takes effect immediately. Open up gradually on faster samples.
        let predicted = .estimateNs(sample.count, sample.triangles)
        let weight    = sample.elapsedNs > predicted ? 1.0 : 0.25
        .structureNs += (structureNs - .structureNs) * weight
        .triangleNs  += (triangleNs - .triangleNs) * weight

        if sample.budgetNs > 0
        {
            // Reserve room when a batch misses the budget. A single indivisible build may
            // exceed it regardless of the reserve. Release the reserve as measured GPU work fits.
            if sample.elapsedNs <= sample.budgetNs
            {
                let progress = sample.elapsedNs / (sample.budgetNs + sample.elapsedNs)
                .admissionScale += (1 - .admissionScale) * progress
            }
            else if sample.count > 1
            {
                .admissionScale *= sample.budgetNs / sample.elapsedNs
            }
        }
    }
}

// Records the builds of a [[RayTracingScene]]: its bottom levels, or its top level.
struct RayTracingScenePass
{
    scene:   maybe *RayTracingScene     // Set by RayTracingScene.declare.
    bottoms: bool
}

impl IRenderPass for RayTracingScenePass
{
    mtd impl record(_: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        let scene = unwrap .scene
        if .bottoms
        {
            for primitive in scene.building
            {
                commands.buildAccelerationStructure(scene.bottoms[primitive])
            }
        }
        else
        {
            commands.buildAccelerationStructure(scene.top, cast(u32, scene.placements.count))
        }
    }
}

impl RayTracingScene
{
    // Keep the cheaper constructor to small workloads on devices that need it.
    const FastBuildTriangleLimit = 4096

    // Number of entries to examine from the first build that has to wait.
    const ProxyLookahead = 16_u64

    // Reports whether `device` traces acceleration structures with ray queries.
    func isSupported(device: IDevice)->bool => device.features().rayQuery

    mtd opDrop()
    {
        Swag.assert(not .positions.isValid() and not .top.isValid(), "release the ray tracing scene before dropping it")
    }

    // Reports whether the bottom levels exist.
    mtd const isBuilt()->bool => .positions.isValid()

    // Returns the address of the top level of the frame, zero when using the software hierarchy.
    mtd const frameTopAddress()->u64 => .placements.count ? .topAddress : 0

    // Destroys every structure and buffer.
    mtd release(device: IDevice)
    {
        if device is VulkanDevice as vulkan where .proxyRecording
        {
            let recording = unwrap .proxyRecording
            for build in .proxyBuilding
            {
                let inputs = ref .proxyInputs[build.primitive]
                if inputs.pending == build.bottom
                {
                    deref inputs = {}
                }

                recording.keepGeometry(build.bottom, build.positions, build.indices)
            }

            vulkan.retainRetiredProxyRecording(recording)
            .proxyRecording = null
            .proxyBuilding.clear()
        }

        if let restore = .cook.pending
        {
            if device is VulkanDevice as vulkan
            {
                vulkan.releaseAccelerationRestore(restore)
            }
        }

        for bottom in .bottoms where bottom.isValid()
        {
            device.destroyAccelerationStructure(bottom)
        }

        for inputs in .proxyInputs
        {
            device.destroyBuffer(inputs.positions)
            device.destroyBuffer(inputs.indices)
            device.destroyAccelerationStructure(inputs.pending)
        }

        .proxyBuilds.clear()
        .bottoms.clear()
        .proxyInputs.clear()
        .building.clear()
        .pendingProxies = false
        .incompleteProxies = false
        .proxyPace      = {}
        .releaseTop(device)
        device.destroyBuffer(.positions)
        device.destroyBuffer(.indices)
        .positions = {}
        .indices   = {}
        .placements.clear()
        .cook = {}
    }

    // Creates the bottom levels of the primitives of `scene`, which the next frame builds.
    mtd build(device: IDevice, scene: *const RayScene, preferFastBuild = false) fail
        where ends .bottoms
        where ends .building
        where ends .proxyInputs
    {
        .release(device)
        defer #fail .release(device)
        .preferFastBuild = preferFastBuild

        var positions: Array!{f32}
        positions.reserve(scene.vertices.count * 3)
        for vertex in scene.vertices
        {
            positions.add([vertex.position.x, vertex.position.y, vertex.position.z])
        }

        var indices: Array!{u32}
        indices.reserve(scene.triangles.count * 3)
        for triangle in scene.triangles
        {
            indices.add([triangle.a, triangle.b, triangle.c])
        }

        let positionBytes = Swag.makeSlice(cast([*] const u8, positions.toSlice().buffer), positions.count * #sizeof(f32))
        let indexBytes    = Swag.makeSlice(cast([*] const u8, indices.toSlice().buffer), indices.count * #sizeof(u32))
        .positions = try device.createBuffer(BufferDesc{size: positionBytes.count, usage: .AccelerationInput}, positionBytes)
        .indices   = try device.createBuffer(BufferDesc{size: indexBytes.count, usage: .AccelerationInput}, indexBytes)

        .proxyInputs.resize(scene.primitives.count)
        .bottoms.reserve(scene.primitives.count)
        .building.reserve(scene.primitives.count)
        for primitive, index in scene.primitives
        {
            if not primitive.triangleCount
            {
                .bottoms.add({})
                continue
            }

            let testsHit = scene.primitiveTestsHits(cast(u32, index))
            let geometries: [1] AccelerationGeometry = [{vertexBuffer: .positions,
                                                         vertexCount: cast(u32, scene.vertices.count),
                                                         indexBuffer: .indices,
                                                         indexOffset: cast(u64, primitive.firstTriangle) * 12,
                                                         indexCount: primitive.triangleCount * 3,
                                                         opaque: not testsHit}]
            .bottoms.add(try device.createAccelerationStructure({level: .Bottom, geometries: geometries, preferFastBuild: preferFastBuild}))
            .building.add(cast(u32, index))
        }
    }

    // Creates the bottom level of primitive `primitive` of `scene`, which entered it through a
    // proxy level of detail, over a copy of its positions and triangles; the next frame builds it.
    mtd enter(device: IDevice, scene: *const RayScene, primitive: u32) fail
    {
        if primitive >= .bottoms.count
        {
            .bottoms.resize(scene.primitives.count)
            .proxyInputs.resize(scene.primitives.count)
        }

        .withdraw(device, primitive)
        defer #fail .withdraw(device, primitive)
        let record = scene.primitives[primitive]
        let span   = scene.spans[primitive]
        if not record.triangleCount
        {
            return
        }

        var positions, indices: Array!{u8}
        positions.resize(cast(u64, span.vertexCount) * 3 * #sizeof(f32))
        indices.resize(cast(u64, record.triangleCount) * 3 * #sizeof(u32))
        let xyz       = cast([*] f32, unwrap positions.buffer)
        let corners   = cast([*] u32, unwrap indices.buffer)
        let vertices  = scene.vertices.toSlice()
        let triangles = scene.triangles.toSlice()
        for vertex, index in vertices[span.firstVertex until span.firstVertex + span.vertexCount]
        {
            xyz[index * 3]     = vertex.position.x
            xyz[index * 3 + 1] = vertex.position.y
            xyz[index * 3 + 2] = vertex.position.z
        }

        for triangle, index in triangles[record.firstTriangle until record.firstTriangle + record.triangleCount]
        {
            corners[index * 3]     = triangle.a - span.firstVertex
            corners[index * 3 + 1] = triangle.b - span.firstVertex
            corners[index * 3 + 2] = triangle.c - span.firstVertex
        }

        let inputs = ref .proxyInputs[primitive]
        if device is VulkanDevice as vk where vk.capturesTransfers()
        {
            let sequence      = try vk.prepareTransferBatch()
            let positionBytes = positions.toSlice()
            let indexBytes    = indices.toSlice()
            vk.holdTransferBytes(#move positions)
            vk.holdTransferBytes(#move indices)
            inputs.uploadSequence = sequence
            inputs.positions      = try device.createBuffer({size: positionBytes.count, usage: .AccelerationInput}, positionBytes)
            inputs.indices        = try device.createBuffer({size: indexBytes.count, usage: .AccelerationInput}, indexBytes)
        }
        else
        {
            inputs.positions = try device.createBuffer({size: positions.count, usage: .AccelerationInput}, positions.toSlice())
            inputs.indices   = try device.createBuffer({size: indices.count, usage: .AccelerationInput}, indices.toSlice())
        }

        let testsHit = scene.primitiveTestsHits(primitive)
        let geometries: [1] AccelerationGeometry = [{vertexBuffer: inputs.positions,
                                                     vertexCount: span.vertexCount,
                                                     indexBuffer: inputs.indices,
                                                     indexCount: record.triangleCount * 3,
                                                     opaque: not testsHit}]
        let fastBuild = .preferFastBuild and record.triangleCount <= FastBuildTriangleLimit
        let bottom    = try device.createAccelerationStructure({level: .Bottom, geometries: geometries, preferFastBuild: fastBuild})
        if device is VulkanDevice and not Swag.jit()
        {
            inputs.pending = bottom
            .proxyBuilds.add({primitive, bottom, inputs.positions, inputs.indices, record.triangleCount})
        }
        else
        {
            .bottoms[primitive] = bottom
            .building.add(primitive)
            .placements.clear()
            .incompleteProxies = false
        }
    }

    // Publishes the last batch, keeping its progress if a bottom level cannot be allocated.
    mtd publishProxies(device: IDevice, scene: *const RayScene, budget: StreamingFrameBudget = {}) fail
    {
        if not .pendingProxies
        {
            for primitive in scene.left
            {
                .withdraw(device, primitive)
            }

            .entering       = 0
            .pendingProxies = true
        }

        var vulkan: maybe *VulkanDevice
        if device is VulkanDevice as native where not Swag.jit()
        {
            vulkan = native
            native.setTransferCapture(true)
        }

        defer
        {
            if vulkan
            {
                vulkan.setTransferCapture(false)
                vulkan.sealStreamBatch()
            }
        }

        while .entering < scene.entered.count
        {
            if not budget.hasRoom() or (vulkan and not vulkan.canQueueStreamTransfer())
            {
                return
            }

            try .enter(device, scene, scene.entered[.entering])
            .entering += 1
        }

        .pendingProxies = false
    }

    // Destroys the bottom level of primitive `primitive` and the copy of its geometry, when it
    // was traced through a proxy level of detail.
    mtd withdraw(device: IDevice, primitive: u32)
    {
        let inputs = ref .proxyInputs[primitive]
        if not inputs.positions.isValid()
        {
            return
        }

        .placements.clear()     // Even a masked placeholder may refer to this bottom.
        .incompleteProxies = false
        device.destroyAccelerationStructure(.bottoms[primitive])
        var retained = false
        for build in .proxyBuilding where build.bottom == inputs.pending
        {
            retained = true
            break
        }

        if not retained
        {
            device.destroyAccelerationStructure(inputs.pending)
            device.destroyBuffer(inputs.positions)
            device.destroyBuffer(inputs.indices)
        }

        .bottoms[primitive] = {}
        deref inputs        = {}
        for waiting, index in .proxyBuilds where waiting.primitive == primitive
        {
            .proxyBuilds.removeAtOrdered(index)
            break
        }

        for waiting, index in .building where waiting == primitive
        {
            .building.removeAtOrdered(index)
            break
        }
    }

    // Exposes completed streamed bottom levels to the frame's next instance table. The
    // previous table or the software scene remains available while the GPU builds the batch.
    mtd publishBuiltProxies(device: IDevice) fail
        where ends any ProfileSnapshot.pipelineSpans
        where ends any ProfileSnapshot.streaming
    {
        let recording = .proxyRecording
        if not recording
        {
            return
        }

        let vulkan = assume cast(*VulkanDevice, device)
        let complete = catch vulkan.proxyRecordingComplete(recording) as error
        {
            let retry = recording.hasRetryableFailure()
            let exhausted = .finishProxyBuilds(device, false, retry)
            if not retry or exhausted
            {
                fail error
            }

            return
        }

        if not complete
        {
            return
        }

        defer #fail discard .finishProxyBuilds(device, false)
        for build in .proxyBuilding
        {
            try vulkan.markAccelerationBuilt(build.bottom)
        }

        .proxyPace.observe(recording.measurements())
        discard .finishProxyBuilds(device, true)
    }

    // Keeps a still-resident build eligible for one retry. Returns whether a retry was exhausted.
    mtd finishProxyBuilds(device: IDevice, publish: bool, retry = false)->bool
    {
        if device is VulkanDevice as vulkan where .proxyRecording
        {
            vulkan.releaseProxyRecording(unwrap .proxyRecording, publish)
            .proxyRecording = null
        }

        var exhausted = false
        for build in .proxyBuilding
        {
            let inputs = ref .proxyInputs[build.primitive]
            let current = inputs.pending == build.bottom
            if current and publish
            {
                device.destroyAccelerationStructure(.bottoms[build.primitive])
                .bottoms[build.primitive] = build.bottom
                inputs.pending = {}
                .placements.clear()
                .incompleteProxies = false
            }
            else if current and retry and not build.retried
            {
                var queued: RayProxyBuild = build
                queued.retried = true
                .proxyBuilds.add(queued)
            }
            else
            {
                device.destroyAccelerationStructure(build.bottom)
                device.destroyBuffer(build.positions)
                device.destroyBuffer(build.indices)
                if current
                {
                    deref inputs = {}
                    exhausted = exhausted or retry
                }
            }
        }

        .proxyBuilding.clear()
        return exhausted
    }

    // Starts builds whose inputs are resident and whose estimated time fits the GPU budget.
    mtd submitProxyBuilds(device: IDevice, budget: StreamingFrameBudget, profile: maybe *ProfileSnapshot) fail
        where ends .proxyBuilding
    {
        if .proxyRecording or .proxyBuilds.isEmpty()
        {
            return
        }

        let vulkan = catch cast(*VulkanDevice, device)
        {
            return
        }
        var batch = .selectProxyBuilds(budget, func|vulkan|(sequence: u64)->bool => vulkan.streamDone(sequence))
        defer #fail .proxyBuilding.clear()
        if not .proxyBuilding.isEmpty()
        {
            var handles: Array!{AccelerationStructureHandle}
            handles.reserve(.proxyBuilding.count)
            for build in .proxyBuilding
            {
                handles.add(build.bottom)
            }

            batch.sample.admissionNs = .proxyPace.admissionNs(batch.sample.budgetNs)
            batch.sample.predictedNs = .proxyPace.estimateNs(batch.sample.count, batch.sample.triangles)
            .proxyRecording          = try vulkan.recordProxyBuilds(handles.toSlice(), batch.sample, profile)
        }

        .consumeProxyBuilds(batch)
    }

    // Selects a batch without removing its entries from the queue. Once a build
    // has to wait, examine only the nearby builds and leave the deferred ones in
    // place. A ready build at the head can still have a batch to itself.
    mtd selectProxyBuilds(budget: StreamingFrameBudget, uploadDone: func||(u64)->bool)->RayProxyBatch
        where ends .proxyBuilding
    {
        .proxyBuilding.clear()
        var batch = RayProxyBatch{sample: {budgetNs: budget.gpuNs}}
        for build, index in .proxyBuilds
        {
            let fromDeferred = index - batch.prefixCount
            if fromDeferred >= ProxyLookahead
            {
                break
            }

            let inputs = ref .proxyInputs[build.primitive]
            if inputs.pending == build.bottom
            {
                if batch.sample.count and not budget.hasRoom()
                {
                    break
                }

                let triangles = batch.sample.triangles + build.triangles
                if not uploadDone(inputs.uploadSequence) or not .proxyPace.admits(batch.sample.count + 1, triangles, batch.sample.budgetNs)
                {
                    continue
                }

                batch.sample.count     += 1
                batch.sample.triangles  = triangles
                .proxyBuilding.add(build)
            }

            // Stale inputs have already been retired. Consume their old queue
            // entries along with the recorded builds.
            if not fromDeferred
            {
                batch.prefixCount += 1
            }
            else
            {
                batch.lookaheadMask |= 1_u32 << fromDeferred
            }
        }

        return batch
    }

    // Drops accepted and stale entries in one shift, leaving the deferred entries in order.
    mtd consumeProxyBuilds(batch: RayProxyBatch)
        where ends .proxyBuilds
    {
        if not batch.lookaheadMask
        {
            .proxyBuilds.removeAtOrdered(0, batch.prefixCount)
            return
        }

        let end = batch.prefixCount + Math.min(.proxyBuilds.count - batch.prefixCount, ProxyLookahead)
        var kept = 0_u64
        for index in batch.prefixCount until end where not (batch.lookaheadMask & (1_u32 << (index - batch.prefixCount)))
        {
            .proxyBuilds[kept] = .proxyBuilds[index]
            kept += 1
        }

        .proxyBuilds.removeAtOrdered(kept, end - kept)
    }

    // Lists the instances of the top level from the instance records of `scene`, prepared for the
    // frame, and writes them to the device, growing the top level when it is too small. The frame
    // then builds the top level.
    mtd prepareFrame(device: IDevice, scene: *const RayScene) fail
        where ends .placements
    {
        Swag.assert(.isBuilt(), "build the ray tracing scene before preparing a frame")
        if (.placements.count or .incompleteProxies) and
           .instanceRevision == scene.instanceRevision and .geometryRevision == scene.revision
        {
            return
        }

        .placements.clear()
        defer #fail .placements.clear()
        .rebuild = false
        .incompleteProxies = false
        .instanceRevision = scene.instanceRevision
        .geometryRevision = scene.revision

        // The instance record packs its custom index into the 24 bits below the ray mask.
        var limit = 0x1000000_u32
        if device is VulkanDevice as vulkan
        {
            limit = cast(u32, Math.min(cast(u64, limit), vulkan.maximumAccelerationInstances()))
        }

        // Retain every placement in the software hierarchy when the top level cannot fit.
        if not scene.instances.count or scene.ordered.isEmpty() or scene.ordered.count > limit
        {
            return
        }

        // A primitive without triangles is placed by an instance that hits nothing: a mask of
        // zero, over the bottom level of any other primitive.
        var anyBottom: AccelerationStructureHandle
        for bottom in .bottoms where bottom.isValid()
        {
            anyBottom = bottom
            break
        }

        let hasBottom = anyBottom.isValid()
        if hasBottom
        {
            .placements.reserve(scene.ordered.count)
        }

        for instance in scene.ordered
        {
            // The shader chooses one traversal for the scene. A masked placeholder
            // can stand for an empty primitive, but hides a published software proxy.
            if not .bottomOf(instance.primitive).isValid() and scene.primitives[instance.primitive].triangleCount
            {
                .placements.clear()
                .incompleteProxies = true
                return
            }

            if not hasBottom
            {
                continue
            }

            var placement = RayPlacement{primitive: instance.primitive}
            for row in 3
            {
                let r = instance.toWorld[row]
                placement.transform[row * 4]     = r.x
                placement.transform[row * 4 + 1] = r.y
                placement.transform[row * 4 + 2] = r.z
                placement.transform[row * 4 + 3] = r.w
            }

            .placements.add(placement)
        }

        if not hasBottom
        {
            return
        }

        let count = cast(u32, .placements.count)
        if count > .capacity
        {
            .releaseTop(device)
            var capacity = Math.min(64_u32, limit)
            while capacity < count
            {
                capacity = Math.min(capacity * 2, limit)
            }

            .instanceBuffer = try device.createBuffer(BufferDesc{size: cast(u64, capacity) * #sizeof(AccelerationInstance), usage: .AccelerationInput}, [])
            .top            = try device.createAccelerationStructure({level: .Top, instanceBuffer: .instanceBuffer, maxInstances: capacity, preferFastBuild: true})
            .topAddress     = device.accelerationStructureAddress(.top)
            .capacity       = capacity
        }

        var placed: Array!{AccelerationInstance}
        placed.reserve(.placements.count)
        for placement, index in .placements
        {
            let bottom = .bottomOf(placement.primitive)

            // traceHardware in tracerays.swg uses bit 0 for rigid instances and bit 1 for the rest pose.
            let mask = bottom.isValid() ? (scene.ordered[index].deforming() ? 2_u32 : 1_u32) : 0
            var instance: AccelerationInstance
            instance.transform       = placement.transform
            instance.customIndexMask = cast(u32, index) | (mask << 24)
            instance.structure       = device.accelerationStructureAddress(bottom.isValid() ? bottom : anyBottom)

            // Inline queries have no hit groups. Carry the material flags in
            // the 24-bit record offset so alpha candidates need no dependent
            // instance, primitive and material reads to classify the hit.
            let material = scene.primitives[placement.primitive].material
            if material < scene.materials.count
            {
                instance.offsetFlags = scene.materials[material].flags & 0x7FFFFF
            }

            // Only a simplified mesh needs its opaque hits exposed to the
            // ray guard. Exact opaque triangles stay on the hardware path.
            if scene.ordered[index].offset > 0
            {
                instance.offsetFlags |= 0x800000 | (cast(u32, AccelerationInstanceFlags.ForceNoOpaque) << 24)
            }

            placed.add(instance)
        }

        try device.writeBuffer(.instanceBuffer, 0, Swag.makeSlice(cast([*] const u8, placed.toSlice().buffer), placed.count * #sizeof(AccelerationInstance)))
        .rebuild = true
    }

    private mtd const bottomOf(primitive: u32)->AccelerationStructureHandle
    {
        return primitive < .bottoms.count ? .bottoms[primitive] : AccelerationStructureHandle{}
    }

    // Adds pending builds to the graph and imports the top level even when it is reused, so
    // tracing passes still declare their reads. An empty scene has no top level.
    //
    // Streamed bottom levels are recorded off the frame on graphics. Build the top there too
    // so its implicit reads of those bottom levels stay in their owning queue family.
    mtd declare(graph: *RenderGraph, recorders: *Array!{IRenderPass})->GraphResource
        where recorders keeps me
        where ends graph
        where ends recorders
    {
        var bottoms: Array!{GraphResource}
        if not .building.isEmpty()
        {
            let pass      = graph.addPass("ray scene bottoms", .Compute)
            let positions = graph.importBuffer("ray positions", .positions)
            let indices   = graph.importBuffer("ray indices", .indices)
            graph.use(pass, positions, .AccelerationInput)
            graph.use(pass, indices, .AccelerationInput)
            for primitive in .building
            {
                let inputs = .proxyInputs[primitive]
                if inputs.positions.isValid()
                {
                    graph.use(pass, graph.importBuffer("ray proxy positions", inputs.positions), .AccelerationInput)
                    graph.use(pass, graph.importBuffer("ray proxy indices", inputs.indices), .AccelerationInput)
                }

                bottoms.add(graph.importAccelerationStructure("bottom level", .bottoms[primitive]))
                graph.write(pass, bottoms[bottoms.count - 1])
            }

            .bottomsPass = RayTracingScenePass{scene: me, bottoms: true}
            recorders.add(ref .bottomsPass)
        }

        if .frameTopAddress() == 0
        {
            return {}
        }

        let top = graph.importAccelerationStructure("top level", .top)
        if not .rebuild
        {
            return top
        }

        let instances = graph.importBuffer("ray instances", .instanceBuffer)
        let pass      = graph.addPass("ray scene top", .Compute)
        for bottom in bottoms
        {
            graph.read(pass, bottom)
        }

        graph.use(pass, instances, .AccelerationInput)
        graph.write(pass, top)
        .topPass = RayTracingScenePass{scene: me, bottoms: false}
        recorders.add(ref .topPass)
        return top
    }

    // Only a successful submission consumes the builds. A failed or skipped frame retries them.
    mtd submitted()
    {
        .building.clear()
        .rebuild = false
    }

    // Destroys the top level and the buffer of its instances.
    mtd releaseTop(device: IDevice)
    {
        if .top.isValid()
        {
            device.destroyAccelerationStructure(.top)
        }

        device.destroyBuffer(.instanceBuffer)
        .top            = {}
        .topAddress     = 0
        .instanceBuffer = {}
        .capacity       = 0
        .rebuild        = false
    }
}
