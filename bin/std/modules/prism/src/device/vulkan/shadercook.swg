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
    attributes:      Array!{VertexAttribute}
    uniformBlocks:   Array!{String}
    samplers:        Array!{String}
    cullMode:        CullMode
    frontFace:       FrontFace
    depthTest:       bool
    depthWrite:      bool
    depthCompare:    CompareOp
    colorWrite:      bool
    alphaToCoverage: bool
    blend:           BlendMode
    depthBias:       f32
    slopeBias:       f32
    variants:        Array!{VulkanVariantFormat}     // Formats compiled with the pipeline, off the frame.
}

// The shaders of a pipeline created from its fallback, cooking on the cook thread of the device,
// and the pipeline built from them there.
//
// The device thread owns the job between runs; the cook thread owns it while its work runs.
#[Swag.NoCopy]
struct VulkanCookJob
{
    device:    maybe *VulkanDevice
    pipeline:  u32        // Handle of the pipeline the result replaces.
    vertex:    String     // The stages, as the device compiles them.
    fragment:  String
    fallback:  VulkanShaderText     // Baked stages for a program that cannot compile shaders.
    state:     VulkanPipelineState
    result:    VulkanPipeline     // The pipeline built from the cooked shaders.
    built:     bool
    error:     String     // Why the shaders did not cook; the fallback then stays.
    cancelled: bool       // The pipeline was destroyed while its shaders cooked.
    deferred:  bool       // The handle has no live pipeline before this job finishes.
    work:      Swag.Work
}

struct VulkanShaderText
{
    vertex, fragment: String
}

impl VulkanCookJob
{
    // Cooks the shaders and builds the pipeline from them, then the variants of the state it lacks.
    mtd run()
    {
        let device = unwrap .device
        if not .built
        {
            var stages = catch .loadStages(device) as failure
            {
                .error = Errors.message(failure)
                return
            }

            .result = catch device.buildPipeline(ref .state, ref stages.vertex, ref stages.fragment) as failure
            {
                .error = Errors.message(failure)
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
                .error = Errors.message(failure)
                return
            }
        }
    }

    private mtd loadStages(device: *VulkanDevice)->{vertex, fragment: Array!{u32}} fail
    {
        let vertex   = device.stageSource(.vertex, .Vertex, "vertex")
        let fragment = device.stageSource(.fragment, .Fragment, "fragment")
        if .fallback.vertex.count
        {
            var knownVertex   = device.shaderCache.find(vertex)
            var knownFragment = device.shaderCache.find(fragment)
            if knownVertex.origin != .Missing and knownFragment.origin != .Missing
            {
                return {#move knownVertex.words, #move knownFragment.words}
            }

            return {try device.shaderCache.load(device.stageSource(.fallback.vertex, .Vertex, "fallback-vertex")),
                    try device.shaderCache.load(device.stageSource(.fallback.fragment, .Fragment, "fallback-fragment"))}
        }

        return {try device.shaderCache.load(vertex), try device.shaderCache.load(fragment)}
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
    // Waits until the queued shader and pipeline cooks finish.
    //
    // A later frame publishes the cooked pipelines. Tools and tests can wait here explicitly.
    mtd waitForShaderCooks()
    {
        for job in .cookJobs
        {
            job.work.wait()
        }
    }
}

impl VulkanDevice
{
    // Returns the owned state of `desc`, with the variant of the formats it states.
    mtd pipelineState(desc: PipelineDesc)->VulkanPipelineState fail
    {
        var result: #returntype
        result.attributes.add(desc.attributes)
        for name in desc.uniformBlocks
        {
            result.uniformBlocks.add(name)
        }

        for name in desc.samplers
        {
            result.samplers.add(name)
        }

        with ref result
        {
            .cullMode        = desc.cullMode
            .frontFace       = desc.frontFace
            .depthTest       = desc.depthTest
            .depthWrite      = desc.depthWrite
            .depthCompare    = desc.depthCompare
            .colorWrite      = desc.colorWrite
            .alphaToCoverage = desc.alphaToCoverage
            .blend           = desc.blend
            .depthBias       = desc.depthBias
            .slopeBias       = desc.slopeBias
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
        // Blocks and samplers get the bindings of their position in the description, in set one;
        // fragment inputs take the locations of the vertex outputs of the same name.
        var bindings: Array!{Vulkan.Shader.BindingAssignment}
        for name, index in state.uniformBlocks
        {
            bindings.add(Vulkan.Shader.BindingAssignment{deref name, 1, cast(u32, index)})
        }

        for name, unit in state.samplers
        {
            bindings.add(Vulkan.Shader.BindingAssignment{deref name, 1, VulkanLegacyUnitBinding + cast(u32, unit)})
        }

        let vertexOutputs = try Vulkan.Shader.Reflection.parse(vertex.toSlice())
        var locations: Array!{Vulkan.Shader.LocationAssignment}
        for output in vertexOutputs.outputs
        {
            locations.add(Vulkan.Shader.LocationAssignment{output.name, output.location})
        }

        try Vulkan.Shader.Remap{bindings: bindings.toSlice()}.apply(vertex.toSlice())
        try Vulkan.Shader.Remap{bindings: bindings.toSlice(), inputs: locations.toSlice()}.apply(fragment.toSlice())
        let stages: [2] Vulkan.Shader.Reflection = [try Vulkan.Shader.Reflection.parse(vertex.toSlice()), try Vulkan.Shader.Reflection.parse(fragment.toSlice())]

        var result: #returntype
        defer #fail .destroyPipelineNow(ref result)
        try checkBindings(stages, ref result.legacy)
        result.layout = .bindless.layout
        try .createLayout(ref result)
        result.vertex   = try .createModule(vertex.toSlice())
        result.fragment = try .createModule(fragment.toSlice())
        with ref result
        {
            .live            = true
            .cullMode        = state.cullMode
            .frontFace       = state.frontFace
            .depthTest       = state.depthTest
            .depthWrite      = state.depthWrite
            .depthCompare    = state.depthCompare
            .colorWrite      = state.colorWrite
            .alphaToCoverage = state.alphaToCoverage
            .blend           = state.blend
            .depthBias       = state.depthBias
            .slopeBias       = state.slopeBias
            .attributes.add(state.attributes.toSlice())
        }

        for format in state.variants
        {
            discard try .createVariant(ref result, format.colors, format.samples, format.depth)
        }

        return result
    }

    // Starts cooking the shaders of pipeline `pipeline`, created from its fallback, on the cook
    // thread.
    mtd queueCook(pipeline: u32, state: #move VulkanPipelineState, vertex, fragment: string, deferred = false, fallback: VulkanShaderText = {})
    {
        let job = Memory.new!{VulkanCookJob}()
        job.device   = me
        job.pipeline = pipeline
        job.vertex   = vertex
        job.fragment = fragment
        job.state    = #move state
        job.deferred = deferred
        job.fallback = fallback
        .cookJobs.add(job)
        job.work.submit(func|job|() { job.run() }, .Background, ref .cookThread)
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
            if job.work.isPending()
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
                    job.work.submit(func|job|() { job.run() }, .Background, ref .cookThread)
                    index += 1
                    continue
                }

                .discardPipeline(owned)
                deref owned = #move job.result
                job.built   = false
                .counters.swappedPipelines += 1
            }
            else if job.error.count
            {
                .counters.failedCooks += 1
                if job.deferred and not job.cancelled
                {
                    .pipelines[job.pipeline - 1].cookError = #move job.error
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
    mtd queueMaterialPipeline(desc: PipelineDesc)->PipelineHandle fail
    {
        var state = try .pipelineState(desc)
        Swag.assert(state.variants.count == 1)
        let vertex   = try .stageText(desc.shaders.glslVertex)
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
        .queueCook(id, #move state, vertex, fragment, deferred: true, fallback: fallback)
        return {id}
    }

    // A render pass may use this handle once its cook has been published.
    mtd materialPipelineReady(handle: PipelineHandle)->bool fail
    {
        let pipeline = try .pipeline(handle)
        if not pipeline.cookError.isEmpty()
        {
            fail Errors.BadParameterError{Errors.mkString(pipeline.cookError)}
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
        for job in .cookJobs
        {
            job.work.wait()
            if job.built
            {
                .destroyPipelineNow(ref job.result)
            }

            Memory.delete(job)
        }

        .cookJobs.clear()
        .cookThread.close()
    }

    // Destroys the objects of `owned` once the GPU no longer uses them.
    mtd discardPipeline(owned: *VulkanPipeline)
    {
        var garbage: VulkanGarbage
        garbage.modules   = [owned.vertex, owned.fragment]
        garbage.setLayout = owned.legacyLayout
        if owned.layout != .bindless.layout
        {
            garbage.layout = owned.layout
        }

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
