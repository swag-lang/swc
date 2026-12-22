#global internal

using Core, Vulkan

// The formats of one variant of a graphics pipeline.
struct VulkanVariantFormat
{
    colors:  VulkanPassFormats
    samples: u32
    depth:   bool
}

// What a graphics pipeline is built from besides its shaders, owned, so that the cook thread
// builds it after the description that gave it is gone.
struct VulkanPipelineState
{
    attributes:       Array!{VertexAttribute}
    cullMode:         CullMode
    frontFace:        FrontFace
    depthTest:        bool
    depthWrite:       bool
    depthCompare:     CompareOp
    colorWrite:       bool
    alphaToCoverage:  bool
    blend:            BlendMode
    depthBias:        f32
    slopeBias:        f32
    dynamicDepthBias: bool
    dynamicFrontFace: bool
    variants:         Array!{VulkanVariantFormat}     // Formats compiled with the pipeline, off the frame.
    name:             String     // Name of the shader modules, from `ShaderSources.name`.
}

// The shaders of a pipeline created from its fallback, cooking on the cook thread of the device,
// and the pipeline built from them there.
//
// The device thread owns the job between runs; the cook thread owns it while its work runs.
#[Swag.NoCopy]
struct VulkanCookJob
{
    device:     maybe *VulkanDevice
    pipeline:   u32     // Handle of the pipeline the result replaces.
    task:       String
    mesh:       String
    vertex:     String     // The stages, as the device compiles them.
    fragment:   String
    fallback:   VulkanShaderText     // Baked stages for a program that cannot compile shaders.
    state:      VulkanPipelineState
    result:     VulkanPipeline     // The pipeline built from the cooked shaders.
    built:      bool
    error:      Swag.Error     // Preserves the failure type and message across the cook thread.
    stageError: bool           // Shader source or compilation failed before Vulkan pipeline creation.
    cancelled:  bool           // The pipeline was destroyed while its shaders cooked.
    deferred:   bool           // The handle has no live pipeline before this job finishes.
    essential:  bool           // The draw cannot use a material fallback before this cook.
    work:       Swag.Work      // Runs the base cook or dispatches the exact cook.
    compile:    Swag.Work      // Exact cooks run on the pool after the dispatcher submits them.
    queuedNs:   u64
}

struct VulkanShaderText
{
    vertex, fragment: String
}

// A pipeline built on the shared task pool ahead of its creation: its stages are found in a tier
// or compiled, then the driver builds it. [[Prism.IDevice.createPipeline]] or
// [[Prism.IDevice.createComputePipeline]] of the same stages and state adopts the result.
//
// The device thread owns the job until it starts and once it finished; the pool owns it while
// its work runs. `started` is read and written under the device's `preparedLock`.
#[Swag.NoCopy]
struct VulkanPreparedPipeline
{
    device:   maybe *VulkanDevice
    compute:  bool
    key:      u64        // Hash of the stages, as the device compiles them.
    vertex:   String     // The vertex stage, or the compute stage; released once built.
    fragment: String
    state:    VulkanPipelineState     // What a graphics pipeline is built from besides its shaders.
    result:   VulkanPipeline
    built:    bool
    started:  bool     // Submitted to the pool, run by the device thread, or dropped: never started again.
    work:     Swag.Work
    queuedNs: u64
}

impl VulkanPreparedPipeline
{
    // Cooks the stages, then builds the pipeline. A failure leaves the job unbuilt: the creation
    // then cooks the stages itself and reports the error.
    mtd run()
    {
        let device   = unwrap .device
        let activity = device.shaderCache.viewActivity
        device.profilePipelineQueue("Queue prepared pipeline", .state.name, .queuedNs)
        let ticket = beginViewPipeline(activity, .state.name)
        defer endViewPipeline(activity, ticket, .built)
        defer
        {
            .vertex.clear()
            .fragment.clear()
        }

        if .compute
        {
            let words = catch device.loadStage(device.stageSource(.vertex, .Compute, "compute"), .state.name, blocking: false) orelse Array!{u32}{}
            if words.isEmpty()
            {
                return
            }

            .result = catch device.buildComputePipeline(words, .state.name) orelse VulkanPipeline{}
            .built  = .result.live
            return
        }

        var vertex   = catch device.loadStage(device.stageSource(.vertex, .Vertex, "vertex"), .state.name, blocking: false) orelse Array!{u32}{}
        var fragment = catch device.loadStage(device.stageSource(.fragment, .Fragment, "fragment"), .state.name, blocking: false) orelse Array!{u32}{}
        if vertex.isEmpty() or fragment.isEmpty()
        {
            return
        }

        .result = catch device.buildPipeline(ref .state, ref vertex, ref fragment) orelse VulkanPipeline{}
        .built  = .result.live
    }

    // Leave at most one prepared pipeline in the pool queue. The scheduler decides how many run.
    mtd runOnPool()
    {
        let device = unwrap .device
        device.preparedLock.lock()
        device.preparedQueued = false
        device.preparedLock.unlock()
        device.startPrepared()
        .run()
    }
}

impl VulkanCookJob
{
    mtd const pending()->bool => .work.isPending() or .compile.isPending()

    mtd wait()
    {
        .work.wait()
        .compile.wait()
    }

    // The dispatcher waits only for admission. Other background work can queue between cooks,
    // and the scheduler owns the budget for work already running.
    mtd dispatch()
    {
        let device = unwrap .device
        .compile.submit(func|device, job = me|()
        {
            device.cookDispatched.signal()
            job.run()
        },
                        .Background)
        device.cookDispatched.wait()
    }

    // Cooks the shaders and builds the pipeline from them, then the variants of the state it lacks.
    mtd run()
    {
        let device   = unwrap .device
        let activity = device.shaderCache.viewActivity
        let queue    = .essential ? "Queue base material pipeline" : "Queue exact material pipeline"
        device.profilePipelineQueue(queue, .state.name, .queuedNs)
        let ticket = beginViewPipeline(activity, .state.name, queued: true)
        defer endViewPipeline(activity, ticket, .error.isEmpty())
        if not .built
        {
            var stages = catch .loadStages(device) as failure
            {
                .stageError = true
                .error.capture(failure)
                return
            }

            catch
            {
                if .mesh.count
                {
                    .result = try device.buildMeshPipeline(ref .state, ref stages.task, ref stages.mesh, ref stages.fragment)
                }
                else
                {
                    .result = try device.buildPipeline(ref .state, ref stages.vertex, ref stages.fragment)
                }
            } as failure
            {
                .error.capture(failure)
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
                .error.capture(failure)
                return
            }
        }
    }

    private mtd loadStages(device: *VulkanDevice)->{vertex, fragment, task, mesh: Array!{u32}} fail
    {
        if .mesh.count
        {
            var stages: #returntype
            if .task.count
            {
                stages.task = try device.loadStage(device.stageSource(.task, .Task, "task"), .state.name, blocking: false)
            }

            stages.mesh     = try device.loadStage(device.stageSource(.mesh, .Mesh, "mesh"), .state.name, blocking: false)
            stages.fragment = try device.loadStage(device.stageSource(.fragment, .Fragment, "fragment"), .state.name, blocking: false)
            return stages
        }

        let vertex   = device.stageSource(.vertex, .Vertex, "vertex")
        let fragment = device.stageSource(.fragment, .Fragment, "fragment")
        if .fallback.vertex.count
        {
            var knownVertex   = device.shaderCache.find(vertex)
            var knownFragment = device.shaderCache.find(fragment)
            if knownVertex.origin != .Missing and knownFragment.origin != .Missing
            {
                return {#move knownVertex.words, #move knownFragment.words, {}, {}}
            }

            return {try device.loadStage(device.stageSource(.fallback.vertex, .Vertex, "fallback-vertex"), .state.name, blocking: false),
                    try device.loadStage(device.stageSource(.fallback.fragment, .Fragment, "fallback-fragment"), .state.name, blocking: false), {}, {}}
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
           .colorWrite != other.colorWrite or
           .alphaToCoverage != other.alphaToCoverage or
           .blend != other.blend or
           .depthBias != other.depthBias or
           .slopeBias != other.slopeBias or
           .dynamicDepthBias != other.dynamicDepthBias or
           .dynamicFrontFace != other.dynamicFrontFace
        {
            return false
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
    // ([[Prism.VulkanDevice.preparePipeline]]) among them.
    //
    // A later frame publishes the cooked pipelines. Tools and tests can wait here explicitly.
    mtd waitForShaderCooks()
    {
        // A prepared pipeline still waiting for a slot on the pool is built here.
        for job in .preparedJobs
        {
            .preparedLock.lock()
            let started = job.started
            job.started = true
            .preparedLock.unlock()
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

    // Starts building the pipeline of `desc` on the shared task pool, for a creation later.
    //
    // Its stages are found in a tier or compiled, then the driver builds the pipeline, with the
    // variant of the attachments `desc` states, off the calling thread. Prepared pipelines enter
    // the pool queue in order, one at a time. Decodes and other background work can queue between
    // them while the workers compile several pipelines concurrently.
    // [[Prism.IDevice.createPipeline]] of the same stages and state takes the built pipeline or waits
    // for a running job. Preparing fixed passes when the device opens moves their work before the
    // first frame.
    // A creation that comes before its job started builds the pipeline itself. A description
    // already prepared and not yet created, or one the device cannot build, is skipped; its
    // creation reports the error.
    mtd preparePipeline(desc: PipelineDesc)
    {
        discard .queueGraphicsPipeline(desc)
    }

    private mtd queueGraphicsPipeline(desc: PipelineDesc)->maybe *VulkanPreparedPipeline
    {
        if not desc.shaders.name.count or
           not desc.shaders.glslVertex.count or
           not desc.shaders.glslFragment.count
        {
            return null
        }

        var state = catch .pipelineState(desc)
        {
            return null
        }

        var vertex   = vulkanSource(desc.shaders.glslVertex, .prelude)
        var fragment = vulkanSource(desc.shaders.glslFragment, .prelude)
        let key      = preparedKey(vertex, fragment, desc.shaders.name)
        if let existing = .findPrepared(false, key, state)
        {
            return existing
        }

        let job = .newPrepared(false, key)
        job.vertex   = #move vertex
        job.fragment = #move fragment
        job.state    = #move state
        .queuePrepared(job)
        .startPrepared()
        return job
    }

    // Starts building the compute pipeline of `desc` on the shared task pool, for a creation
    // later, as [[Prism.VulkanDevice.preparePipeline]] does for a graphics pipeline.
    mtd prepareComputePipeline(desc: ComputePipelineDesc)
    {
        discard .queueComputePipeline(desc)
    }
}

impl VulkanDevice
{
    mtd queueComputePipeline(desc: ComputePipelineDesc)->maybe *VulkanPreparedPipeline
    {
        if not desc.shaders.name.count or not desc.shaders.glslCompute.count or not .caps.compute
        {
            return null
        }

        var compute = vulkanSource(desc.shaders.glslCompute, .prelude)
        let key     = preparedKey(compute, "", desc.shaders.name)
        if let job = .findPrepared(true, key, null)
        {
            return job
        }

        let job = .newPrepared(true, key)
        job.vertex     = #move compute
        job.state.name = desc.shaders.name
        .queuePrepared(job)
        .startPrepared()
        return job
    }

    // Take only a completed result. A miss never waits on the worker
    // and never falls through to synchronous compilation.
    mtd adoptCompute(desc: ComputePipelineDesc)->PipelineHandle => .adoptPrepared(.queueComputePipeline(desc))

    mtd adoptGraphics(desc: PipelineDesc)->PipelineHandle => .adoptPrepared(.queueGraphicsPipeline(desc))

    private mtd adoptPrepared(job: maybe *VulkanPreparedPipeline)->PipelineHandle
    {
        if not job
        {
            return {}
        }

        scope
        {
            Sync.scopedLock(ref .preparedLock)
            if not job.started or job.work.isPending() or not job.built
            {
                return {}
            }

            for index in .preparedJobs.count where .preparedJobs[index] == job
            {
                .preparedJobs.removeAt(index)
                break
            }
        }

        let pipeline = .addPipeline(#move job.result)
        job.built = false
        Memory.delete(job)
        .counters.adoptedPipelines += 1
        return pipeline
    }

    // Checks whether a frame can adopt the native compute pipeline without waiting or compiling.
    mtd preparedComputeReady(desc: ComputePipelineDesc)->bool
    {
        let job = .queueComputePipeline(desc)
        Sync.scopedLock(ref .preparedLock)
        return job and job.started and not job.work.isPending() and job.built
    }

    // Stores `pipeline` under a new handle.
    mtd addPipeline(pipeline: #move VulkanPipeline)->PipelineHandle
    {
        let id = allocate(ref .pipelines, func(p: *const VulkanPipeline)->bool => not p.live)
        .pipelines[id - 1] = #move pipeline
        return {id}
    }

    // Builds a compute pipeline from the SPIR-V of its stage.
    //
    // Reads only what the device fixed when it opened, so that a job of the shared task pool
    // builds pipelines while the device thread records and submits.
    mtd buildComputePipeline(words: Array!{u32}, name: string)->VulkanPipeline fail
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
            .stage  = {stage: .VK_SHADER_STAGE_COMPUTE_BIT, module: result.vertex, pName: "main".buffer}
            .layout = result.layout
        }

        scope
        {
            let driver = .beginPipelineWork("Vulkan create compute pipeline")
            defer driver.finish(asset: name)
            try check(.vkd.vkCreateComputePipelines(.device, .pipelineCache, 1, ref info, null, ref result.pipeline), "vkCreateComputePipelines")
        }

        .nameObject(.VK_OBJECT_TYPE_PIPELINE, cast(u64, result.pipeline), name)
        result.live = true
        return result
    }

    // Returns the key of prepared stages: a hash of their text, as the device compiles it.
    func preparedKey(first, second, name: string)->u64 => Hash.xxHash64(name, Hash.xxHash64(second, Hash.xxHash64(first)))

    // Returns a new prepared pipeline, which the caller fills before it queues it.
    mtd newPrepared(compute: bool, key: u64)->*VulkanPreparedPipeline
    {
        let job = Memory.new!{VulkanPreparedPipeline}()
        job.device  = me
        job.compute = compute
        job.key     = key
        return job
    }

    // Registers the filled prepared pipeline `job`, ready to be submitted as a worker takes the previous one.
    mtd queuePrepared(job: *VulkanPreparedPipeline)
    {
        .preparedLock.lock()
        job.queuedNs = .pipelineProfile ? snapshotNow() : 0
        .preparedJobs.add(job)
        .preparedLock.unlock()
        .counters.preparedPipelines += 1
    }

    // Submits the oldest prepared pipeline if no other one is waiting in the background queue.
    // Once a worker takes it, that worker submits the next one before compiling.
    //
    // A job reads as started only once it is submitted, so whoever finds it started can wait for
    // its work. Submitting under the lock needs worker threads: without them the submission runs
    // the job, which takes the lock as it finishes. A process without them, whose count never
    // drops once it has some, prepares nothing ahead: each creation builds its pipeline.
    mtd startPrepared()
    {
        if Swag.workerCount() == 0
        {
            return
        }

        .preparedLock.lock()
        defer .preparedLock.unlock()
        if .preparedQueued
        {
            return
        }

        for job in .preparedJobs where not job.started
        {
            job.started     = true
            .preparedQueued = true
            job.work.submit(func|job|() { job.runOnPool() }, .Background)
            return
        }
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

    mtd beginPipelineWork(operation: string)->ProfileWork
    {
        if let profile = .pipelineProfile where profile.isRecording()
        {
            return profile.beginWork(operation, pipeline: true)
        }

        return {}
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
    mtd takePrepared(compute: bool, key: u64, state: maybe *const VulkanPipelineState)->{found: bool, pipeline: VulkanPipeline}
    {
        var result: #returntype
        let job = .findPrepared(compute, key, state)
        if not job
        {
            return result
        }

        // A job that has not started yet is dropped: building the pipeline here costs the same
        // as running the job here, and the pool keeps its slots for the next ones.
        .preparedLock.lock()
        let started = job.started
        job.started = true
        for index in .preparedJobs.count where .preparedJobs[index] == job
        {
            .preparedJobs.removeAt(index)
            break
        }

        .preparedLock.unlock()
        if started and job.work.isPending()
        {
            .counters.awaitedPipelines += 1
            let waiting = .beginPipelineWork("Wait for pipeline cook")
            job.work.wait()
            waiting.finish(asset: job.state.name)
        }

        if job.built
        {
            result.found    = true
            result.pipeline = #move job.result
            job.built       = false
            .counters.adoptedPipelines += 1
        }

        Memory.delete(job)
        return result
    }

    // Returns the owned state of `desc`, with the variant of the formats it states.
    mtd pipelineState(desc: PipelineDesc)->VulkanPipelineState fail
    {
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
            .colorWrite       = desc.colorWrite
            .alphaToCoverage  = desc.alphaToCoverage
            .blend            = desc.blend
            .depthBias        = desc.depthBias
            .slopeBias        = desc.slopeBias
            .dynamicDepthBias = desc.dynamicDepthBias
            .dynamicFrontFace = desc.dynamicFrontFace
        }

        if not desc.attachments.samples
        {
            return result
        }

        // Stated formats compile with the pipeline, off the frame path.
        var colors: VulkanPassFormats
        if not desc.attachments.noColor
        {
            if not desc.attachments.colorCount or desc.attachments.colorCount > .caps.maxColorImages
            {
                fail Errors.BadParameterError{"a pipeline draws into one color image, or several up to the most the device draws into at once"}
            }

            colors.count      = desc.attachments.colorCount
            colors.formats[0] = vulkanFormat(desc.attachments.color)
            for index in 1 until colors.count
            {
                colors.formats[index] = vulkanFormat(desc.attachments.extraColors[index - 1])
            }
        }

        result.variants.add({colors, .supportedSamples(desc.attachments.samples), desc.attachments.depth})
        return result
    }

    // Builds a graphics pipeline from the SPIR-V of its stages, which it remaps, and the variants
    // `state` lists.
    //
    // Reads only what the device fixed when it opened, so that the cook thread builds pipelines
    // while the device thread records and submits.
    mtd buildPipeline(state: *const VulkanPipelineState, vertex, fragment: *Array!{u32})->VulkanPipeline fail
    {
        // Fragment inputs take the locations of the vertex outputs of the same name.
        let vertexOutputs = try Vulkan.Shader.Reflection.parse(vertex.toSlice())
        var locations: Array!{Vulkan.Shader.LocationAssignment}
        for output in vertexOutputs.outputs
        {
            locations.add(Vulkan.Shader.LocationAssignment{output.name, output.location})
        }

        try Vulkan.Shader.Remap{inputs: locations.toSlice()}.apply(fragment.toSlice())
        let stages: [2] Vulkan.Shader.Reflection = [try Vulkan.Shader.Reflection.parse(vertex.toSlice()), try Vulkan.Shader.Reflection.parse(fragment.toSlice())]

        var result: #returntype
        defer #fail .destroyPipelineNow(ref result)
        try checkBindings(stages)
        result.layout   = .bindless.layout
        result.vertex   = try .createModule(vertex.toSlice(), state.name)
        result.fragment = try .createModule(fragment.toSlice(), state.name)
        try .finishPipeline(ref result, state)
        return result
    }

    // Builds a mesh pipeline from the SPIR-V of its task stage (empty for none), its mesh stage
    // and its fragment stage, which it remaps, and the variants `state` lists.
    mtd buildMeshPipeline(state: *const VulkanPipelineState, task, mesh, fragment: *Array!{u32})->VulkanPipeline fail
    {
        // Fragment inputs take the locations of the mesh outputs of the same name.
        let meshOutputs = try Vulkan.Shader.Reflection.parse(mesh.toSlice())
        var locations: Array!{Vulkan.Shader.LocationAssignment}
        for output in meshOutputs.outputs
        {
            locations.add(Vulkan.Shader.LocationAssignment{output.name, output.location})
        }

        try Vulkan.Shader.Remap{inputs: locations.toSlice()}.apply(fragment.toSlice())
        var stages: Array!{Vulkan.Shader.Reflection}
        if task.count
        {
            stages.add(try Vulkan.Shader.Reflection.parse(task.toSlice()))
        }

        stages.add(meshOutputs)
        stages.add(try Vulkan.Shader.Reflection.parse(fragment.toSlice()))

        var result: #returntype
        defer #fail .destroyPipelineNow(ref result)
        try checkBindings(stages.toSlice())
        result.layout = .bindless.layout
        if task.count
        {
            result.task = try .createModule(task.toSlice(), state.name)
        }

        result.mesh     = try .createModule(mesh.toSlice(), state.name)
        result.fragment = try .createModule(fragment.toSlice(), state.name)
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
            .name             = state.name
            .cullMode         = state.cullMode
            .frontFace        = state.frontFace
            .depthTest        = state.depthTest
            .depthWrite       = state.depthWrite
            .depthCompare     = state.depthCompare
            .colorWrite       = state.colorWrite
            .alphaToCoverage  = state.alphaToCoverage
            .blend            = state.blend
            .depthBias        = state.depthBias
            .slopeBias        = state.slopeBias
            .dynamicDepthBias = state.dynamicDepthBias
            .dynamicFrontFace = state.dynamicFrontFace
            .attributes.add(state.attributes.toSlice())
        }

        for format in state.variants
        {
            discard try .createVariant(pipeline, format.colors, format.samples, format.depth)
        }
    }

    // Starts cooking the shaders of pipeline `pipeline`, created from its fallback, on the cook
    // thread.
    mtd queueCook(pipeline: u32, state: #move VulkanPipelineState, vertex, fragment: string, deferred = false, fallback: VulkanShaderText = {}, task: string = "", mesh: string = "", essential = false)
    {
        let job = Memory.new!{VulkanCookJob}()
        job.device    = me
        job.pipeline  = pipeline
        job.task      = task
        job.mesh      = mesh
        job.vertex    = vertex
        job.fragment  = fragment
        job.state     = #move state
        job.deferred  = deferred
        job.essential = essential
        job.fallback  = fallback
        .cookJobs.add(job)
        .submitMaterialCook(job)
    }

    private mtd submitMaterialCook(job: *VulkanCookJob)
    {
        reportViewCook(.shaderCache.viewActivity, .Pipelines, .Queued)
        job.queuedNs = .pipelineProfile ? snapshotNow() : 0
        if job.essential
        {
            job.work.submit(func|job|() { job.run() }, .Background, ref .baseCookThread)
            return
        }

        job.work.submit(func|job|() { job.dispatch() }, .Background, ref .cookDispatcher)
    }

    // Swaps in the pipelines whose shaders cooked, at the start of a submission: no compilation
    // happens here. A pipeline that met formats on the frame path while it cooked goes back to the
    // cook thread to build their variants first.
    mtd swapCooked()
    {
        var index = 0_u64
        while index < .cookJobs.count
        {
            let job = .cookJobs[index]
            if job.pending()
            {
                index += 1
                continue
            }

            if not job.cancelled and job.error.isEmpty()
            {
                let owned   = ref .pipelines[job.pipeline - 1]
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
                    index += 1
                    continue
                }

                .discardPipeline(owned)
                deref owned = #move job.result
                job.built   = false
                .counters.swappedPipelines += 1
            }
            else if not job.error.isEmpty()
            {
                .counters.failedCooks += 1
                if job.deferred and not job.cancelled
                {
                    .pipelines[job.pipeline - 1].stageError = job.stageError
                    .pipelines[job.pipeline - 1].cookError  = #move job.error
                }
            }

            if job.built
            {
                .destroyPipelineNow(ref job.result)
            }

            Memory.delete(job)
            .cookJobs.removeAt(index)
        }
    }

    // Reserves a handle whose shaders and stated attachment variant are built by the cook thread.
    mtd queueMaterialPipeline(desc: PipelineDesc, essential = false)->PipelineHandle fail
    {
        try desc.shaders.checkName()
        var state = try .pipelineState(desc)
        Swag.assert(state.variants.count == 1)
        var vertex, task, mesh: String
        if desc.shaders.glslMesh.count
        {
            if desc.shaders.glslTask.count
            {
                task = try .meshStageText(desc.shaders.glslTask)
            }

            mesh = try .meshStageText(desc.shaders.glslMesh)
        }
        else
        {
            vertex = try .stageText(desc.shaders.glslVertex)
        }

        let fragment = try .stageText(desc.shaders.glslFragment)
        var fallback: VulkanShaderText
        if not .shaderCache.canCompile() and
           desc.fallback.glslVertex.count and
           desc.fallback.glslFragment.count
        {
            fallback.vertex   = try .stageText(desc.fallback.glslVertex)
            fallback.fragment = try .stageText(desc.fallback.glslFragment)
        }

        let id = allocate(ref .pipelines, func(p: *const VulkanPipeline)->bool => not p.live)
        .pipelines[id - 1].live = true
        .queueCook(id, #move state, vertex, fragment, deferred: true, fallback: fallback, task: task, mesh: mesh, essential: essential)
        return {id}
    }

    // A render pass may use this handle once its cook has been published.
    mtd materialPipelineReady(handle: PipelineHandle, optional = false)->bool fail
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

        return pipeline.layout != cast(VkPipelineLayout, 0)
    }

    // Marks the cook of pipeline `pipeline` cancelled: its result is destroyed instead of swapped.
    mtd cancelCook(pipeline: u32)
    {
        for job in .cookJobs where job.pipeline == pipeline
        {
            job.cancelled = true
        }
    }

    // Waits for the cooks in flight, destroys what they built, and stops the cook thread.
    mtd stopCooking()
    {
        // No prepared job starts once the device stops; the started ones finish. The jobs leave
        // the list under the lock: a pool thread that finishes a job looks through the list for the
        // next one, and must not find a job deleted here.
        var jobs: Array!{*VulkanPreparedPipeline}
        .preparedLock.lock()
        swap(ref jobs, ref .preparedJobs)
        for job in jobs
        {
            job.started = true
        }

        .preparedLock.unlock()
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
            job.wait()
            if job.built
            {
                .destroyPipelineNow(ref job.result)
            }

            Memory.delete(job)
        }

        .cookJobs.clear()
        .cookDispatcher.close()
        .cookDispatched.release()
        .baseCookThread.close()
    }

    // Destroys the objects of `owned` once the GPU no longer uses them.
    mtd discardPipeline(owned: *VulkanPipeline)
    {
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
