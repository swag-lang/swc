#global internal

using Core, Vulkan

// The formats of one variant of a graphics pipeline.
struct VulkanVariantFormat
{
    colors:  VulkanPassFormats
    samples: u32
    depth:   bool
}

// What a graphics pipeline is built from besides its shaders, owned, so that a pipeline lane
// builds it after the description that gave it is gone.
struct VulkanPipelineState
{
    attributes:       Array!{VertexAttribute}
    cullMode:         CullMode
    frontFace:        FrontFace
    depthTest:        bool
    depthWrite:       bool
    depthCompare:     CompareOp
    colorWriteMasks:  [MaxColorImages] ColorWriteMask
    alphaToCoverage:  bool
    blend:            BlendMode
    depthBias:        f32
    slopeBias:        f32
    dynamicDepthBias: bool
    dynamicFrontFace: bool
    topology:         PrimitiveTopology
    variants:         Array!{VulkanVariantFormat}     // Formats compiled with the pipeline, off the frame.
    name:             String     // Name of the shader modules, from `ShaderSources.name`.
}

// The stages of a graphics pipeline, as a lookup or a compilation gives them.
struct VulkanStageWords
{
    vertex, fragment, task, mesh: StageWords
}

// What the lookup of the stages of a [[VulkanCookJob]] found.
enum VulkanStageOrigin: u32
{
    Unknown      // The lookup has not ended, or the job does none.
    Cached       // A tier holds every stage: only the driver has work left.
    Missing      // A stage must be compiled.
}

// The shaders of a pipeline created from its fallback, cooking on a pipeline lane of the device,
// and the pipeline built from them there.
//
// The device thread owns the job between runs; a lane owns it while its work runs.
#[Swag.NoCopy]
struct VulkanCookJob
{
    device:     maybe *VulkanDevice
    pipeline:   u64     // Identity of the pipeline the result replaces.
    task:       KeptStage
    mesh:       KeptStage
    vertex:     KeptStage     // The stages, as the device compiles them.
    fragment:   KeptStage
    fallback:   VulkanShaderText     // Baked stages for a program that cannot compile shaders.
    state:      VulkanPipelineState
    result:     VulkanPipeline     // The built pipeline, or its retained cookError on failure.
    built:      bool
    stageError: bool           // Shader source or compilation failed before Vulkan pipeline creation.
    cancelled:  bool           // The result belongs to a destroyed pipeline or a discarded reload.
    deferred:   bool           // The handle has no live pipeline before this job finishes.
    essential:  bool           // The draw cannot use a material fallback before this cook.
    searched:   bool           // The job has a lookup, and no lane takes it before its end unless it is essential.
    waiting:    bool           // In the lane queue, guarded by the device's pipelineLock.
    lookup:     Swag.Work      // Finds the stages in the cache before a lane takes the job.
    origin:     Swag.AtomicValue!{u32}     // A [[VulkanStageOrigin]].
    found:      VulkanStageWords     // The stages of a `Cached` job, owned by the lookup, then by the lane.
    work:       Swag.Work      // Runs the cook on a pipeline lane.
    queuedNs:   u64
    queueOrder: u64
    askedRound: Swag.AtomicValue!{u64}     // The [[VulkanDevice.pipelineRound]] in which a draw last asked for the pipeline.
    reloaded:   Array!{ReloadedStage}     // The stages of a pipeline whose shader files changed, in place of those above.
    folder:     u32     // The [[VulkanShaderReload.folder]] that they come from.
    reloadSave: u64     // The save that supplied these stage texts.
    shaderHash: u64     // The hash to remember once the new stage texts are published.
}

// The device thread owns the jobs and this index. A pipeline can temporarily have more than
// one job during cancellation and reload; those uncommon lookups keep the array's first match.
struct VulkanCookIndexEntry
{
    job:   maybe *VulkanCookJob
    count: u64
}

struct VulkanCookIndex
{
    entries: HashTable!{u64, VulkanCookIndexEntry}
}

impl VulkanCookIndex
{
    mtd add(job: *VulkanCookJob)
    {
        let entry = ref .entries.findOrAdd(job.pipeline).value
        if not entry.count
        {
            entry.job = job
        }
        entry.count += 1
    }

    // `jobs` is the array after removing `job`; removeAt may have reordered it.
    mtd remove(job: *VulkanCookJob, jobs: [..] const (*VulkanCookJob))
    {
        let found = unwrap .entries.tryFind(job.pipeline)
        found.value.count -= 1
        if not found.value.count
        {
            .entries.remove(job.pipeline)
        }
        else if found.value.count == 1
        {
            for remaining in jobs where remaining.pipeline == job.pipeline
            {
                found.value.job = remaining
                break
            }
        }
    }

    mtd const find(pipeline: u64, jobs: [..] const (*VulkanCookJob))->maybe *VulkanCookJob
    {
        let found = .entries.tryFind(pipeline)
        if not found
        {
            return null
        }
        if found.value.count == 1
        {
            return found.value.job
        }
        for job in jobs where job.pipeline == pipeline
        {
            return job
        }
        return null
    }
}

struct VulkanShaderText
{
    vertex, fragment: KeptStage
}

// A pipeline built on the pipeline lanes ahead of its creation: its stages are found in a tier
// or compiled, then the driver builds it. [[Gpu.IDevice.createPipeline]] or
// [[Gpu.IDevice.createComputePipeline]] of the same stages and state adopts the result.
//
// The device thread owns the job until it starts and once it finished; its lane owns it while
// its work runs. `started` is read and written under the device's `pipelineLock`.
#[Swag.NoCopy]
struct VulkanPreparedPipeline
{
    device:   maybe *VulkanDevice
    compute:  bool
    key:      u64           // Hash of the stages, as the device compiles them.
    vertex:   KeptStage     // The vertex stage, or the compute stage; released once built.
    fragment: KeptStage
    state:    VulkanPipelineState     // What a graphics pipeline is built from besides its shaders.
    result:   VulkanPipeline
    built:    bool
    started:  bool     // Given to a lane, run by the device thread, or dropped: never started again.
    work:       Swag.Work
    queuedNs:   u64
    queueOrder: u64
}

impl VulkanPreparedPipeline
{
    // Observes the result after the work completes, with the device's pipeline lock held.
    mtd const readiness()->PipelineReadiness
    {
        if not .started or .work.isPending()
        {
            return .Pending
        }

        return .built ? PipelineReadiness.Ready : .Failed
    }

    // Cooks the stages, then builds the pipeline. A failure leaves the job unbuilt: the creation
    // then cooks the stages itself and reports the error.
    mtd run()
    {
        let device   = unwrap .device
        let observer = device.pipelineObserver
        device.profilePipelineQueue("Queue prepared pipeline", .state.name, .queuedNs)
        let ticket = observer?.begin(.state.name, queued: true) orelse 0
        defer observer?.finish(ticket, .built)
        defer
        {
            .vertex.clear()
            .fragment.clear()
        }

        if .compute
        {
            let words = catch device.loadStage(stageRequest(.vertex.source(), .Compute, "compute"), .state.name, blocking: false) orelse StageWords{}
            if words.isEmpty()
            {
                return
            }

            .result = catch device.buildComputePipeline(words, .state.name) orelse VulkanPipeline{}
            .built  = .result.live
            return
        }

        var vertex   = catch device.loadStage(stageRequest(.vertex.source(), .Vertex, "vertex"), .state.name, blocking: false) orelse StageWords{}
        var fragment = catch device.loadStage(stageRequest(.fragment.source(), .Fragment, "fragment"), .state.name, blocking: false) orelse StageWords{}
        if vertex.isEmpty() or fragment.isEmpty()
        {
            return
        }

        .result = catch device.buildPipeline(ref .state, ref vertex, ref fragment) orelse VulkanPipeline{}
        .built  = .result.live
    }
}

impl VulkanCookJob
{
    mtd pending()->bool => (unwrap .device).isCookWaiting(me) or .lookup.isPending() or .work.isPending()

    // Finishes the cook, on the calling thread when no lane took it yet.
    mtd wait()
    {
        if (unwrap .device).takeWaitingCook(me)
        {
            .run()
        }
        else
        {
            .work.wait()
        }
    }

    // Cooks the shaders and builds the pipeline from them, then the variants of the state it lacks.
    mtd run()
    {
        let device   = unwrap .device
        let observer = device.pipelineObserver
        let queue    = .essential ? "Queue base material pipeline" : "Queue exact material pipeline"
        device.profilePipelineQueue(queue, .state.name, .queuedNs)
        let ticket = observer?.begin(.state.name, queued: true) orelse 0
        defer observer?.finish(ticket, .result.cookError.isEmpty())
        if not .built
        {
            if not .reloaded.isEmpty()
            {
                .result = catch device.buildReloaded(me) as failure
                {
                    .result.cookError.capture(failure)
                    return
                }

                .built = true
                return
            }

            var stages = catch .loadStages(device) as failure
            {
                .stageError = true
                .result.cookError.capture(failure)
                return
            }

            catch
            {
                if not .mesh.isEmpty()
                {
                    .result = try device.buildMeshPipeline(ref .state, ref stages.task, ref stages.mesh, ref stages.fragment)
                }
                else
                {
                    .result = try device.buildPipeline(ref .state, ref stages.vertex, ref stages.fragment)
                }
            } as failure
            {
                .result.cookError.capture(failure)
                return
            }

            .built = true
            return
        }

        for format in .state.variants
        {
            if .result.hasVariant(deref format)
            {
                continue
            }

            discard catch device.createVariant(ref .result, format.colors, format.samples, format.depth) as failure
            {
                .result.cookError.capture(failure)
                return
            }
        }
    }

    mtd const stageOrigin()->VulkanStageOrigin => cast #bit (VulkanStageOrigin, .origin.load())

    // Finds every stage in the cache. A lane takes the jobs that need no compilation first.
    mtd findStages(device: *VulkanDevice)
    {
        var stages: VulkanStageWords
        let known = findInto(device, .vertex, .Vertex, "vertex", ref stages.vertex) and
                    findInto(device, .fragment, .Fragment, "fragment", ref stages.fragment) and
                    findInto(device, .task, .Task, "task", ref stages.task) and
                    findInto(device, .mesh, .Mesh, "mesh", ref stages.mesh)
        if known
        {
            .found = #move stages
        }

        .origin.store(cast(u32, known ? VulkanStageOrigin.Cached : VulkanStageOrigin.Missing))
    }

    private func findInto(device: *VulkanDevice, stage: KeptStage, kind: ShaderTextStage, name: string, words: *StageWords)->bool
    {
        if stage.isEmpty()
        {
            return true
        }

        var found = device.findStage(stageRequest(stage.source(), kind, name))
        deref words = #move found.words
        return found.found
    }

    private mtd loadStages(device: *VulkanDevice)->VulkanStageWords fail
    {
        .lookup.wait()
        if .stageOrigin() == .Cached
        {
            return #move .found
        }

        if not .mesh.isEmpty()
        {
            var stages: #returntype
            if not .task.isEmpty()
            {
                stages.task = try device.loadStage(stageRequest(.task.source(), .Task, "task"), .state.name, blocking: false)
            }

            stages.mesh     = try device.loadStage(stageRequest(.mesh.source(), .Mesh, "mesh"), .state.name, blocking: false)
            stages.fragment = try device.loadStage(stageRequest(.fragment.source(), .Fragment, "fragment"), .state.name, blocking: false)
            return stages
        }

        let vertex   = stageRequest(.vertex.source(), .Vertex, "vertex")
        let fragment = stageRequest(.fragment.source(), .Fragment, "fragment")
        if not .fallback.vertex.isEmpty()
        {
            var knownVertex   = device.findStage(vertex)
            var knownFragment = device.findStage(fragment)
            if knownVertex.found and knownFragment.found
            {
                return {#move knownVertex.words, #move knownFragment.words, {}, {}}
            }

            return {try device.loadStage(stageRequest(.fallback.vertex.source(), .Vertex, "fallback-vertex"), .state.name, blocking: false),
                    try device.loadStage(stageRequest(.fallback.fragment.source(), .Fragment, "fallback-fragment"), .state.name, blocking: false), {}, {}}
        }

        return {try device.loadStage(vertex, .state.name, blocking: false), try device.loadStage(fragment, .state.name, blocking: false), {}, {}}
    }
}

impl VulkanPipelineState
{
    // Returns whether a pipeline built from `me` and one built from `other` are the same.
    mtd const matches(other: *const VulkanPipelineState)->bool
    {
        if .attributes.count != other.attributes.count or
           .variants.count != other.variants.count
        {
            return false
        }

        if .cullMode != other.cullMode or
           .frontFace != other.frontFace or
           .depthTest != other.depthTest or
           .depthWrite != other.depthWrite or
           .depthCompare != other.depthCompare or
           .alphaToCoverage != other.alphaToCoverage or
           .blend != other.blend or
           .depthBias != other.depthBias or
           .slopeBias != other.slopeBias or
           .dynamicDepthBias != other.dynamicDepthBias or
           .dynamicFrontFace != other.dynamicFrontFace or
           .topology != other.topology
        {
            return false
        }

        for index in MaxColorImages
        {
            if .colorWriteMasks[index] != other.colorWriteMasks[index]
            {
                return false
            }
        }

        for index in .attributes.count
        {
            let a = .attributes[index]
            let b = other.attributes[index]
            if a.location != b.location or
               a.format != b.format or
               a.slot != b.slot or
               a.offset != b.offset
            {
                return false
            }
        }

        for index in .variants.count
        {
            let a = .variants[index]
            let b = other.variants[index]
            if a.colors != b.colors or a.samples != b.samples or a.depth != b.depth
            {
                return false
            }
        }

        return true
    }
}

impl VulkanPipeline
{
    // Returns whether the pipeline has the variant of `format`.
    mtd const hasVariant(format: VulkanVariantFormat)->bool
    {
        for variant in .variants where variant.colors == format.colors and
                                       variant.samples == format.samples and
                                       variant.depth == format.depth
        {
            return true
        }

        return false
    }
}

public impl VulkanDevice
{
    // Waits until the queued shader and pipeline cooks finish, the prepared pipelines
    // ([[Gpu.VulkanDevice.preparePipeline]]) among them.
    //
    // A later frame publishes the cooked pipelines. Tools and tests can wait here explicitly.
    mtd waitForShaderCooks()
    {
        // A prepared pipeline still waiting for a lane is built here.
        for job in .preparedJobs
        {
            .pipelineLock.lock()
            let started = job.started
            job.started = true
            .pipelineLock.unlock()
            if started
            {
                job.work.wait()
            }
            else
            {
                job.run()
            }
        }

        for job in .cookJobs
        {
            job.wait()
        }
    }

    // Makes a material pipeline drawable, waiting for its own cook when needed.
    // Propagates an error from the cook of `handle`.
    mtd waitForMaterialPipeline(handle: PipelineHandle) fail
    {
        while not try .materialPipelineReady(handle)
        {
            var pending: maybe *VulkanCookJob
            for job in .cookJobs where job.pipeline == handle.id
            {
                pending = job
                break
            }

            if not pending
            {
                fail Errors.BadParameterError{"the material pipeline has no pending cook"}
            }

            pending.wait()
            .publishCompletedPipelines()
        }
    }

    // Starts building the pipeline of `desc` on the threads that build pipelines, for a creation later.
    //
    // Its stages are found in a tier or compiled, then the driver builds the pipeline, with the
    // variant of the attachments `desc` states, off the calling thread. Several pipelines build
    // at once, in the order they were prepared, whatever the shared task pool is busy with.
    // [[Gpu.IDevice.createPipeline]] of the same stages and state takes the built pipeline or waits
    // for a running job. Preparing fixed passes when the device opens moves their work before the
    // first frame.
    // A creation that comes before its job started builds the pipeline itself. A description
    // already prepared and not yet created, or one the device cannot build, is skipped; its
    // creation reports the error. Set `retryFailed` to queue a completed failed request again,
    // for example after installing shader packs in a tier.
    mtd preparePipeline(desc: PipelineDesc, retryFailed = false)
        where ends .preparedJobs
    {
        discard .queueGraphicsPipeline(desc, retryFailed)
    }

    mtd queueGraphicsPipeline(given: PipelineDesc, retryFailed = false)->maybe *VulkanPreparedPipeline
    {
        let desc = catch given.resolved()
        {
            return null
        }

        if desc.shaders.vertex.isEmpty() or desc.shaders.fragment.isEmpty()
        {
            return null
        }

        var state = catch .pipelineState(desc)
        {
            return null
        }

        let key = preparedKey(desc.shaders.vertex, desc.shaders.fragment, desc.shaders.name)
        if let existing = .findPrepared(false, key, state) where not retryFailed or not .discardFailedPreparation(existing)
        {
            return existing
        }

        let job = .newPrepared(false, key)
        job.vertex   = KeptStage.of(desc.shaders.vertex)
        job.fragment = KeptStage.of(desc.shaders.fragment)
        job.state    = #move state
        .queuePrepared(job)
        .startPipelines()
        return job
    }

    // Starts building the compute pipeline of `desc` off the calling thread, for a creation
    // later, as [[Gpu.VulkanDevice.preparePipeline]] does for a graphics pipeline. Its
    // `retryFailed` option has the same guarantees.
    mtd prepareComputePipeline(desc: ComputePipelineDesc, retryFailed = false)
        where ends .preparedJobs
    {
        discard .queueComputePipeline(desc, retryFailed)
    }
}

impl VulkanDevice
{
    mtd queueComputePipeline(given: ComputePipelineDesc, retryFailed = false)->maybe *VulkanPreparedPipeline
        where ends .preparedJobs
    {
        let desc = catch given.resolved()
        {
            return null
        }

        if desc.shaders.compute.isEmpty() or not .caps.compute
        {
            return null
        }

        var compute = .computeStage(desc.shaders.compute)
        let key     = preparedKey(compute.source(), {}, desc.shaders.name)
        if let existing = .findPrepared(true, key, null) where not retryFailed or not .discardFailedPreparation(existing)
        {
            return existing
        }

        let job = .newPrepared(true, key)
        job.vertex     = #move compute
        job.state.name = desc.shaders.name
        .queuePrepared(job)
        .startPipelines()
        return job
    }

    // Take only a completed result. A miss never waits on the worker
    // and never falls through to synchronous compilation.
    public mtd adoptCompute(desc: ComputePipelineDesc)->PipelineHandle => .trackShaders(.adoptPrepared(.queueComputePipeline(desc)), desc.shaders)

    public mtd adoptGraphics(desc: PipelineDesc)->PipelineHandle => .trackShaders(.adoptPrepared(.queueGraphicsPipeline(desc)), desc.shaders)

    // A worker has released a completed failure. A new job can use the current tiers.
    private mtd discardFailedPreparation(job: *VulkanPreparedPipeline)->bool
    {
        scope
        {
            Sync.scopedLock(ref .pipelineLock)
            if job.readiness() != .Failed
            {
                return false
            }

            .removePrepared(job)
        }

        Memory.delete(job)
        return true
    }

    // Removes the job while the pipeline lock is held, preserving the queue order.
    private mtd removePrepared(job: *VulkanPreparedPipeline)
    {
        for index in .preparedJobs.count where .preparedJobs[index] == job
        {
            .preparedJobs.removeAtOrdered(index)
            return
        }
    }

    private mtd adoptPrepared(job: maybe *VulkanPreparedPipeline)->PipelineHandle
    {
        if not job
        {
            return {}
        }

        scope
        {
            Sync.scopedLock(ref .pipelineLock)
            if job.readiness() != .Ready
            {
                return {}
            }

            .removePrepared(job)
        }

        job.built = false
        job.result.prepared = job
        let pipeline = catch .addPipeline(#move job.result) orelse PipelineHandle{}
        if pipeline.isValid()
        {
            .counters.adoptedPipelines += 1
        }

        return pipeline
    }

    // Checks whether a frame can adopt the native compute pipeline without waiting or compiling.
    public mtd preparedComputeReady(desc: ComputePipelineDesc)->bool
        where ends .preparedJobs
    {
        return .preparedStatus(.queueComputePipeline(desc)) == .Ready
    }

    mtd preparedStatus(job: maybe *VulkanPreparedPipeline)->PipelineReadiness
    {
        if not job
        {
            return .Unavailable
        }

        Sync.scopedLock(ref .pipelineLock)
        return job.readiness()
    }

    // Stores `pipeline` under a new handle.
    mtd addPipeline(pipeline: #move VulkanPipeline)->PipelineHandle fail
        where ends .pipelines
        where ends .freePipelines
    {
        var owned = pipeline
        defer #fail .destroyPipelineNow(ref owned)
        let id = try allocate(ref .pipelines, ref .freePipelines)
        owned.handleId = id
        .pipelines[resourceSlot(id) - 1] = #move owned
        return {id}
    }

    // Builds a compute pipeline from the SPIR-V of its stage.
    //
    // Reads only what the device fixed when it opened, so that the pipeline lanes build
    // pipelines while the device thread records and submits.
    mtd buildComputePipeline(words: StageWords, name: string)->VulkanPipeline fail
    {
        let stages: [1] Vulkan.Shader.Reflection = [try Vulkan.Shader.Reflection.parse(words.toSlice())]

        var result: #returntype
        defer #fail .destroyPipelineNow(ref result)
        try checkBindings(stages)
        result.layout  = .bindless.layout
        result.compute = true
        result.vertex  = try .createModule(words.toSlice(), name)
        with var info: VkComputePipelineCreateInfo
        {
            .stage  = {stage: .VK_SHADER_STAGE_COMPUTE_BIT, module: result.vertex, pName: stages[0].entryPoint.buffer}
            .layout = result.layout
        }

        scope
        {
            let driver = .beginPipelineWork("Vulkan create compute pipeline")
            defer driver.finish(asset: name)
            var cache = try .openPipelineCache(words.hash())
            defer .closePipelineCache(ref cache)
            try check(.vkd.vkCreateComputePipelines(.device, cache.cache, 1, ref info, null, ref result.pipeline), "vkCreateComputePipelines")
            cache.built = true
        }

        .nameObject(.VK_OBJECT_TYPE_PIPELINE, cast(u64, result.pipeline), name)
        result.live = true
        return result
    }

    // Returns a compute stage as the device compiles it: a text depends on the size of its storage buffers.
    mtd const computeStage(stage: StageSource)->KeptStage
    {
        if not stage.code and .shaderCache
        {
            return {text: .shaderCache.specializeCompute(stage.wholeText(), .caps.maxStorageBufferBytes, false)}
        }

        return KeptStage.of(stage)
    }

    // Returns the key of prepared stages: a hash of their text, as the device compiles it, or of their SPIR-V.
    public func preparedKey(first, second: StageSource, name: string)->u64
    {
        func hashOf(stage: StageSource, seed: u64)->u64
        {
            if let code = stage.code
            {
                return Hash.xxHash64(Slice.asBytes(code.words), seed)
            }

            return Hash.xxHash64(stage.wholeText(), seed)
        }

        return Hash.xxHash64(name, hashOf(second, hashOf(first, 0)))
    }

    // Returns a new prepared pipeline, which the caller fills before it queues it.
    mtd newPrepared(compute: bool, key: u64)->*VulkanPreparedPipeline
    {
        let job = Memory.new!{VulkanPreparedPipeline}()
        job.device  = me
        job.compute = compute
        job.key     = key
        return job
    }

    // Registers the filled prepared pipeline `job`, ready for a lane.
    mtd queuePrepared(job: *VulkanPreparedPipeline)
        where .preparedJobs keeps job
        where ends .preparedJobs
    {
        .pipelineLock.lock()
        .pipelineQueueOrder += 1
        job.queueOrder = .pipelineQueueOrder
        job.queuedNs   = .pipelineProfile ? deviceProfileNow() : 0
        .preparedJobs.add(job)
        .pipelineLock.unlock()
        .counters.preparedPipelines += 1
        .pipelineObserver?.queue(.Queued)
    }

    // Returns the prepared pipeline no creation took yet with stages `key` and `state`, if any.
    mtd findPrepared(compute: bool, key: u64, state: maybe *const VulkanPipelineState)->maybe *VulkanPreparedPipeline
    {
        for job in .preparedJobs where job.compute == compute and job.key == key
        {
            if compute or job.state.matches(unwrap state)
            {
                return job
            }
        }

        return null
    }

    // Sends the pipeline work that begins from now on to `profile`, or to nothing. Returns false, and changes nothing,
    // when the device already has a receiver.
    //
    // A receiver must outlive the work it saw begin. Detach it before it goes, then wait for that work.
    public mtd attachPipelineProfile(profile: maybe IDeviceProfile)->bool
        where me keeps profile
    {
        Sync.scopedLock(ref .profileLock)
        if profile and .pipelineProfile
        {
            return false
        }

        .pipelineProfile = profile
        return true
    }

    mtd beginPipelineWork(operation: string)->DeviceProfileWork
        where result from me or operation
    {
        Sync.scopedLock(ref .profileLock)
        return .pipelineProfile?.begin(operation, true) orelse DeviceProfileWork{}
    }

    // Queue timing begins at enqueue and is emitted on the worker when it takes the job.
    mtd profilePipelineQueue(operation, name: string, queuedNs: u64)
    {
        if queuedNs
        {
            var span = .beginPipelineWork(operation)
            span.start = queuedNs
            span.finish(asset: name)
        }
    }

    // Takes the pipeline prepared with stages `key` and `state`, waiting for its job when it is
    // still running; nothing when none was prepared, or when it could not be built.
    mtd takePrepared(compute: bool, key: u64, state: maybe *const VulkanPipelineState)->struct {found: bool, pipeline: VulkanPipeline}
    {
        var result: #returntype
        let job = .findPrepared(compute, key, state)
        if not job
        {
            return result
        }

        // A job that has not started yet is dropped: building the pipeline here costs the same
        // as running the job here, and the lanes keep to the next ones.
        .pipelineLock.lock()
        let started = job.started
        job.started = true
        .removePrepared(job)
        .pipelineLock.unlock()
        if not started
        {
            .pipelineObserver?.queue(.Dropped)
        }

        if started and job.work.isPending()
        {
            .counters.awaitedPipelines += 1
            let waiting = .beginPipelineWork("Wait for pipeline cook")
            job.work.wait()
            waiting.finish(asset: job.state.name)
        }

        if job.built
        {
            result.found             = true
            result.pipeline          = #move job.result
            result.pipeline.prepared = job
            job.built                = false
            .counters.adoptedPipelines += 1
            return result
        }

        Memory.delete(job)
        return result
    }

    // Keeps the released `pipeline` for the next creation of the same stages and state, and returns whether it did.
    //
    // A scene or a view that leaves releases its passes, and the one that follows asks for the same ones.
    mtd keepPrepared(pipeline: *VulkanPipeline)->bool
        where ends .preparedJobs
    {
        let request = pipeline.prepared
        if not request or not .pipelineConcurrency()
        {
            return false
        }

        let job: *VulkanPreparedPipeline = request
        if .findPrepared(job.compute, job.key, ref job.state)
        {
            return false
        }

        pipeline.prepared = null
        job.result        = #move deref pipeline
        job.built         = true
        Sync.scopedLock(ref .pipelineLock)
        .preparedJobs.add(job)
        return true
    }

    // Returns the owned state of `desc`, with the variant of the formats it states.
    mtd pipelineState(desc: PipelineDesc)->VulkanPipelineState fail
    {
        if not .caps.independentColorWrites and desc.usesIndependentColorWrites()
        {
            fail Errors.BadParameterError{"the device cannot use different color write masks for its attachments"}
        }

        var result: #returntype
        result.name = desc.shaders.name
        result.attributes.add(desc.attributes)
        with ref result
        {
            .cullMode         = desc.cullMode
            .frontFace        = desc.frontFace
            .depthTest        = desc.depthTest
            .depthWrite       = desc.depthWrite
            .depthCompare     = desc.depthCompare
            for index in MaxColorImages
            {
                .colorWriteMasks[index] = desc.writtenChannels(index)
            }
            .alphaToCoverage  = desc.alphaToCoverage
            .blend            = desc.blend
            .depthBias        = desc.depthBias
            .slopeBias        = desc.slopeBias
            .dynamicDepthBias = desc.dynamicDepthBias
            .dynamicFrontFace = desc.dynamicFrontFace
            .topology         = desc.topology
        }

        if not desc.attachments.samples
        {
            return result
        }

        // Stated formats compile with the pipeline, off the frame path.
        var supported = .sampleCounts
        if desc.attachments.depth
        {
            supported &= cast(u32, .depthAttachment.sampleCounts)
        }

        var colors: VulkanPassFormats
        if not desc.attachments.noColor
        {
            if not desc.attachments.colorCount or desc.attachments.colorCount > .caps.maxColorImages
            {
                fail Errors.BadParameterError{"a pipeline draws into one color image, or several up to the most the device draws into at once"}
            }

            colors.count = desc.attachments.colorCount
            for index in colors.count
            {
                let format = index == 0 ? desc.attachments.color : desc.attachments.extraColors[index - 1]
                colors.formats[index] = vulkanFormat(format)
                supported &= cast(u32, .targetFormatLimits[cast(u32, format)].attachment.sampleCounts)
            }
        }

        if not (supported & 1)
        {
            fail Errors.BadParameterError{"the stated Vulkan pipeline attachments have no common sample count"}
        }

        result.variants.add({colors, samplesInMask(desc.attachments.samples, supported), desc.attachments.depth})
        return result
    }

    // Builds a graphics pipeline from the SPIR-V of its stages and the variants `state` lists.
    //
    // Reads only what the device fixed when it opened, so that the lanes build pipelines
    // while the device thread records and submits.
    mtd buildPipeline(state: *const VulkanPipelineState, vertex, fragment: *StageWords)->VulkanPipeline fail
    {
        let stages: [2] Vulkan.Shader.Reflection = [try Vulkan.Shader.Reflection.parse(vertex.toSlice()), try Vulkan.Shader.Reflection.parse(fragment.toSlice())]

        var result: #returntype
        defer #fail .destroyPipelineNow(ref result)
        try checkBindings(stages)
        result.layout   = .bindless.layout
        result.vertex   = try .createModule(vertex.toSlice(), state.name)
        result.fragment = try .createModule(fragment.toSlice(), state.name)
        result.stages   = fragment.hash(vertex.hash())
        result.entries  = {vertex: stages[0].entryPoint, fragment: stages[1].entryPoint}
        try .finishPipeline(ref result, state)
        return result
    }

    // Builds a mesh pipeline from the SPIR-V of its task stage (empty for none), its mesh stage
    // and its fragment stage, and the variants `state` lists.
    mtd buildMeshPipeline(state: *const VulkanPipelineState, task, mesh, fragment: *StageWords)->VulkanPipeline fail
    {
        var stages: Array!{Vulkan.Shader.Reflection}
        if not task.isEmpty()
        {
            stages.add(try Vulkan.Shader.Reflection.parse(task.toSlice()))
        }

        stages.add(try Vulkan.Shader.Reflection.parse(mesh.toSlice()))
        stages.add(try Vulkan.Shader.Reflection.parse(fragment.toSlice()))

        var result: #returntype
        defer #fail .destroyPipelineNow(ref result)
        try checkBindings(stages.toSlice())
        result.layout = .bindless.layout
        if not task.isEmpty()
        {
            result.task         = try .createModule(task.toSlice(), state.name)
            result.entries.task = stages[0].entryPoint
        }

        result.mesh             = try .createModule(mesh.toSlice(), state.name)
        result.fragment         = try .createModule(fragment.toSlice(), state.name)
        result.stages           = fragment.hash(mesh.hash(task.hash()))
        result.entries.mesh     = stages[stages.count - 2].entryPoint
        result.entries.fragment = stages[stages.count - 1].entryPoint
        try .finishPipeline(ref result, state)
        return result
    }

    // Gives `pipeline`, whose modules are made, the fixed-function state of `state` and builds the
    // variants it lists.
    mtd finishPipeline(pipeline: *VulkanPipeline, state: *const VulkanPipelineState) fail
    {
        with pipeline
        {
            .live             = true
            pipeline.name             = state.name
            .cullMode         = state.cullMode
            .frontFace        = state.frontFace
            .depthTest        = state.depthTest
            .depthWrite       = state.depthWrite
            .depthCompare     = state.depthCompare
            .colorWriteMasks  = state.colorWriteMasks
            .alphaToCoverage  = state.alphaToCoverage
            .blend            = state.blend
            .depthBias        = state.depthBias
            .slopeBias        = state.slopeBias
            .dynamicDepthBias = state.dynamicDepthBias
            .dynamicFrontFace = state.dynamicFrontFace
            .topology         = state.topology
            .attributes.add(state.attributes.toSlice())
        }

        for format in state.variants
        {
            discard try .createVariant(pipeline, format.colors, format.samples, format.depth)
        }

        if pipeline.variants.count
        {
            pipeline.prebuiltVariant = pipeline.variants[0]
        }
    }

    // Starts cooking the shaders of pipeline `pipeline`, created from its fallback, on a
    // pipeline lane.
    mtd queueCook(pipeline: u64, state: #move VulkanPipelineState, vertex, fragment: StageSource, deferred = false, fallback: VulkanShaderText = {}, task: StageSource = {}, mesh: StageSource = {}, essential = false)
    {
        let job = Memory.new!{VulkanCookJob}()
        job.device    = me
        job.pipeline  = pipeline
        job.task      = KeptStage.of(task)
        job.mesh      = KeptStage.of(mesh)
        job.vertex    = KeptStage.of(vertex)
        job.fragment  = KeptStage.of(fragment)
        job.state     = #move state
        job.deferred  = deferred
        job.essential = essential
        job.fallback  = fallback
        .cookJobs.add(job)
        .cookIndex.add(job)
        .submitMaterialCook(job)
    }

    mtd submitMaterialCook(job: *VulkanCookJob)
    {
        .pipelineObserver?.queue(.Queued)
        job.queuedNs = .pipelineProfile ? deviceProfileNow() : 0

        // Without a thread to build it, the pipeline is built here.
        if Swag.jit()
        {
            job.run()
            return
        }

        .pipelineLock.lock()
        .pipelineQueueOrder += 1
        job.queueOrder = .pipelineQueueOrder
        job.waiting = true
        .waitingCooks.add(job)

        if not job.built and job.reloaded.isEmpty()
        {
            job.searched = true
            // Not background work: under memory pressure the scheduler admits none, and no lane would
            // ever take the job.
            job.lookup.submit(func|device = me, job|()
            {
                job.findStages(device)
                device.startPipelines()
            })
        }

        .pipelineLock.unlock()
        .startPipelines()
    }

    // Reports whether the shaders of `handle` are in no cache, so that its pipeline comes after a
    // compilation, or never does.
    public mtd isCompiling(handle: PipelineHandle)->bool
    {
        if let job = .cookIndex.find(handle.id, .cookJobs.toSlice())
        {
            return job.stageOrigin() == .Missing or not job.searched
        }

        // Without a job, it is ready or it failed.
        return not (catch .materialPipelineReady(handle, optional: true) orelse false)
    }

    // A save can publish only once every live pipeline can take its result.
    private mtd prepareReloadPublication()->bool
    {
        for job in .cookJobs where not job.reloaded.isEmpty() and job.pending()
        {
            return false
        }

        let reload = ref .reload
        Sync.scopedLock(ref reload.lock)
        var stale  = false
        var failed = false
        for job in .cookJobs where not job.reloaded.isEmpty()
        {
            job.cancelled = job.cancelled or not findResource(ref .pipelines, job.pipeline)
            stale  = stale or job.folder != reload.folder or job.reloadSave != reload.status.saves
            failed = failed or (not job.cancelled and not job.result.cookError.isEmpty())
        }

        if stale or failed
        {
            for job in .cookJobs where not job.reloaded.isEmpty() and not job.cancelled
            {
                if job.folder == reload.folder
                {
                    let pipeline = ref reload.pipelines[resourceSlot(job.pipeline) - 1]
                    pipeline.waiting     = pipeline.waiting or stale
                    pipeline.retryOnSave = not stale
                    reload.hasWaiting    = reload.hasWaiting or stale
                }

                job.cancelled = stale or job.result.cookError.isEmpty()
            }

            return true
        }

        var ready = true
        for job in .cookJobs where not job.reloaded.isEmpty() and not job.cancelled
        {
            if not .completeCookFormats(job, unwrap findResource(ref .pipelines, job.pipeline))
            {
                ready = false
            }
        }

        return ready
    }

    // Adds any attachment variants drawn while the job was running.
    private mtd completeCookFormats(job: *VulkanCookJob, owned: *const VulkanPipeline)->bool
    {
        var missing = false
        for variant in owned.variants
        {
            let format = VulkanVariantFormat{variant.colors, variant.samples, variant.depth}
            if not job.result.hasVariant(format)
            {
                job.state.variants.add(format)
                missing = true
            }
        }

        if missing
        {
            .submitMaterialCook(job)
        }

        return not missing
    }

    // Swaps in the pipelines whose shaders cooked, at the start of a submission: no compilation
    // happens here. A pipeline that met formats on the frame path while it cooked goes back to the
    // lanes to build their variants first.
    public mtd publishCompletedPipelines()
    {
        .pipelineRound += 1
        let publishReload = not .reload.hasBatch or .prepareReloadPublication()
        var index = 0_u64
        while index < .cookJobs.count
        {
            let job = .cookJobs[index]
            if job.pending() or (not publishReload and not job.reloaded.isEmpty())
            {
                index += 1
                continue
            }

            let owned = findResource(ref .pipelines, job.pipeline)
            job.cancelled = job.cancelled or not owned
            if owned and not job.cancelled and job.result.cookError.isEmpty()
            {
                if job.reloaded.isEmpty()
                {
                    if not .completeCookFormats(job, owned)
                    {
                        index += 1
                        continue
                    }
                }
                else
                {
                    .reload.pipelines[resourceSlot(job.pipeline) - 1].built = job.shaderHash
                    .endReload(job)
                }

                .discardPipeline(owned)
                deref owned    = #move job.result
                owned.handleId = job.pipeline
                job.built      = false
                .counters.swappedPipelines += 1
            }
            else if not job.reloaded.isEmpty()
            {
                .endReload(job)
            }
            else if not job.result.cookError.isEmpty()
            {
                .counters.failedCooks += 1
                if owned and job.deferred and not job.cancelled
                {
                    owned.stageError = job.stageError
                    owned.cookError  = #move job.result.cookError
                }
            }

            if job.built
            {
                .destroyPipelineNow(ref job.result)
            }

            .cookJobs.removeAt(index)
            .cookIndex.remove(job, .cookJobs.toSlice())
            Memory.delete(job)
        }

        if .reload.hasBatch and publishReload
        {
            .reload.hasBatch = false
        }
    }

    // Reserves a handle whose shaders and stated attachment variant are built by a pipeline lane.
    public mtd queueMaterialPipeline(given: PipelineDesc, essential = false)->PipelineHandle fail
        where ends .pipelines
    {
        let desc  = try given.resolved()
        var state = try .pipelineState(desc)
        Swag.assert(state.variants.count == 1)
        var vertex, task, mesh: StageSource
        if not desc.shaders.mesh.isEmpty()
        {
            if not desc.shaders.task.isEmpty()
            {
                task = try .requiredMeshStage(desc.shaders.task)
            }

            mesh = try .requiredMeshStage(desc.shaders.mesh)
        }
        else
        {
            vertex = try requiredStage(desc.shaders.vertex)
        }

        let fragment = try requiredStage(desc.shaders.fragment)
        var fallback: VulkanShaderText
        if not (.shaderCache?.canCookStage() orelse false) and
           not desc.fallback.vertex.isEmpty() and
           not desc.fallback.fragment.isEmpty()
        {
            fallback.vertex   = KeptStage.of(desc.fallback.vertex)
            fallback.fragment = KeptStage.of(desc.fallback.fragment)
        }

        let id = try allocate(ref .pipelines, ref .freePipelines)
        with ref .pipelines[resourceSlot(id) - 1]
        {
            .handleId = id
            .live     = true
        }

        .queueCook(id, #move state, vertex, fragment, deferred: true, fallback: fallback, task: task, mesh: mesh, essential: essential)
        return .trackShaders({id}, desc.shaders)
    }

    // A render pass may use this handle once its cook has been published.
    public mtd materialPipelineReady(handle: PipelineHandle, optional = false)->bool fail
    {
        let pipeline = try .pipeline(handle)
        if not pipeline.cookError.isEmpty()
        {
            // A shader failure or a memory refusal can leave an optional pipeline
            // on its drawable fallback. The original error still applies to required draws.
            if optional
            {
                if pipeline.stageError
                {
                    return false
                }

                if pipeline.cookError.value() is ResultError as native where
                    native.result == .VK_ERROR_OUT_OF_HOST_MEMORY or native.result == .VK_ERROR_OUT_OF_DEVICE_MEMORY
                {
                    return false
                }
            }

            try pipeline.cookError.raise()
        }

        if pipeline.layout != cast(VkPipelineLayout, 0)
        {
            return true
        }

        if let job = .cookIndex.find(handle.id, .cookJobs.toSlice())
        {
            job.askedRound.store(.pipelineRound)
        }

        return false
    }

    // Marks the cook of pipeline `pipeline` cancelled: its result is destroyed instead of swapped.
    mtd cancelCook(pipeline: u64)
    {
        for job in .cookJobs where job.pipeline == pipeline
        {
            job.cancelled = true
        }
    }

    // Drops the pipelines no lane took, waits for those being built, destroys what they built,
    // and stops the lanes.
    mtd stopCooking()
    {
        // No job starts once the device stops; the started ones finish. The jobs leave the lists
        // under the lock: a lane that finishes a job looks through them for the next one, and must
        // not find a job deleted here.
        var jobs: Array!{*VulkanPreparedPipeline}
        .pipelineLock.lock()
        .pipelineLaneLimit = 0
        for job in .waitingCooks
        {
            job.waiting = false
        }
        .waitingCooks.clear()
        swap(ref jobs, ref .preparedJobs)
        for job in jobs
        {
            job.started = true
        }

        .pipelineLock.unlock()
        for job in jobs
        {
            job.work.wait()
            if job.built
            {
                .destroyPipelineNow(ref job.result)
            }

            Memory.delete(job)
        }

        for job in .cookJobs
        {
            job.lookup.wait()
            job.work.wait()
            if job.built
            {
                .destroyPipelineNow(ref job.result)
            }

            Memory.delete(job)
        }

        .cookJobs.clear()
        .cookIndex.entries.clear()
        for lane in .pipelineLanes
        {
            lane.executor.close()
            Memory.delete(lane)
        }

        .pipelineLanes.clear()
    }

    // Destroys the objects of `owned` once the GPU no longer uses them.
    mtd discardPipeline(owned: *VulkanPipeline)
    {
        if let request = owned.prepared
        {
            Memory.delete(request)
            owned.prepared = null
        }

        var garbage: VulkanGarbage
        garbage.modules = [owned.vertex, owned.fragment, owned.task, owned.mesh]
        if owned.pipeline != cast(VkPipeline, 0)
        {
            garbage.pipelines.add(owned.pipeline)
        }

        for variant in owned.variants
        {
            garbage.pipelines.add(variant.pipeline)
        }

        .discardLater(#move garbage)
    }
}

public impl IPipelineReadiness for VulkanDevice
{
    mtd impl graphicsPipelineStatus(desc: PipelineDesc)->PipelineReadiness
        => .preparedStatus(.queueGraphicsPipeline(desc))

    mtd impl computePipelineStatus(desc: ComputePipelineDesc)->PipelineReadiness
        => .preparedStatus(.queueComputePipeline(desc))
}
