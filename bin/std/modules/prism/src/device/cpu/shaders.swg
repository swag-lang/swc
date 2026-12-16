#global internal

using Core

// Vertex shader locations the CPU device carries from a vertex attribute to the shader.
const CpuMaxLocations = 16_u32

// A pipeline of a [[Prism.CpuDevice]]: the parsed SPIR-V of its stages and the fixed-function
// state of its description.
struct CpuPipeline
{
    live:       bool
    generation: u32
    slot:       u32
    compute:    bool

    // The state of a graphics pipeline.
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
    attributes:      Array!{VertexAttribute}
    pushBytes:       u32

    vertex:         SoftGpu.Spirv.Module
    vertexEntry:    u32     // Index of the entry point `main` among those of the module.
    fragment:       SoftGpu.Spirv.Module
    fragmentEntry:  u32
    compiled:       SoftGpu.Spirv.Module     // The compute stage of a compute pipeline.
    compiledEntry:  u32

    // What the fragment stage asks of the rasterizer.
    varyingCount:      u32
    flatMask:          u32
    noPerspectiveMask: u32
    centroidMask:      u32
    writesDepth:       bool
    mayDiscard:        bool
    earlyTests:        bool
    sampleShading:     bool
}

// Where the CPU device turns GLSL into the modules SoftGpu runs.
//
// The stages are the Prism GLSL of the Vulkan device, with the same version line and prelude, and
// the same SPIR-V: compiled by shaderc, or found in a cook tier. The set and binding numbers
// come from the SPIR-V, and are those of the prelude: set zero, binding zero for the texture
// table, one for the samplers, two for the storage buffers, three for the storage images. This
// file and `bindings.swg` are the only ones that know it.
impl CpuDevice
{
    // Returns one stage of Prism GLSL as the device compiles it: its version line and prelude, then
    // the text.
    mtd stageText(text: string)->String fail
    {
        if not text.count
        {
            fail Errors.BadParameterError{"the CPU device compiles GLSL, and the pipeline has none for one of its stages"}
        }

        return vulkanSource(text, .prelude)
    }

    // Returns the cook source of a stage whose text [[Prism.CpuDevice.stageText]] returned.
    mtd stageSource(glsl: string, stage: Vulkan.Shader.Stage, fileName: string)->Vulkan.Shader.Source
    {
        return {text: glsl, stage: stage, fileName: fileName, dialect: .Implicit, features: .shaderFeatures}
    }

    // Returns the SPIR-V of `source`: found in a tier, else compiled on the calling thread.
    mtd loadStage(source: Vulkan.Shader.Source)->Array!{u32} fail
    {
        var clock: Time.Stopwatch
        clock.start()
        defer .counters.loadMicros += clock.elapsedMicroseconds()
        var cooked = .shaderCache.cook(source)
        if cooked.origin == .Missing
        {
            fail Vulkan.Shader.CompileError{Errors.mkString(cooked.error)}
        }

        return #move cooked.words
    }

    // Parses the words of a stage into a module and finds its entry point.
    func parseStage(words: [..] const u32, module: *SoftGpu.Spirv.Module, entry: *u32, counters: *CpuDeviceStats) fail
    {
        var clock: Time.Stopwatch
        clock.start()
        defer counters.parseMicros += clock.elapsedMicroseconds()
        deref module = try SoftGpu.Spirv.Module.parse(words)
        for point, index in module.entryPoints
        {
            if point.name == "main"
            {
                deref entry = cast(u32, index)
                return
            }
        }

        fail Errors.BadParameterError{"a shader stage has no entry point named main"}
    }

    // Reads what the fragment stage of a pipeline asks of the rasterizer.
    func readFragmentTraits(pipeline: *CpuPipeline)
    {
        let entry = ref pipeline.fragment.entryPoints[pipeline.fragmentEntry]
        pipeline.varyingCount      = 0
        pipeline.flatMask          = 0
        pipeline.noPerspectiveMask = 0
        pipeline.centroidMask      = 0
        pipeline.sampleShading     = false
        for input in entry.inputs
        {
            if input.location >= SoftGpu.Raster.MaxVaryings
            {
                continue
            }

            let bit = 1_u32 << input.location
            pipeline.varyingCount = Math.max(pipeline.varyingCount, input.location + 1)
            if input.flat
            {
                pipeline.flatMask |= bit
            }

            if input.noPerspective
            {
                pipeline.noPerspectiveMask |= bit
            }

            if input.centroid
            {
                pipeline.centroidMask |= bit
            }

            if input.perSample
            {
                pipeline.sampleShading = true
            }
        }

        pipeline.writesDepth = entry.writesDepth
        pipeline.mayDiscard  = entry.discards or entry.usesSampleMask
        pipeline.earlyTests  = entry.earlyFragmentTests
        if entry.readsSampleId
        {
            pipeline.sampleShading = true
        }
    }

    // Creates the record of a pipeline with the fixed-function state of `desc`.
    mtd makePipeline(desc: PipelineDesc)->*CpuPipeline fail
    {
        let result = .pipelines.take()
        with result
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
            .pushBytes       = desc.pushConstantBytes
            .attributes.add(desc.attributes)
        }

        return result
    }

    // Compiles the stages of a graphics pipeline and creates it.
    mtd createGraphics(desc: PipelineDesc)->PipelineHandle fail
    {
        if desc.pushConstantBytes > MaxPushConstantBytes
        {
            fail Errors.BadParameterError{"the push constants of the pipeline exceed the largest block the device takes"}
        }

        if desc.shaders.glslMesh.count
        {
            fail Errors.BadParameterError{"the CPU device has no mesh shaders"}
        }

        for attribute in desc.attributes
        {
            if attribute.slot >= MaxVertexSlots
            {
                fail Errors.BadParameterError{"vertex buffer slots must be below 8"}
            }

            if attribute.location >= CpuMaxLocations
            {
                fail Errors.BadParameterError{"vertex attribute locations must be below 16"}
            }
        }

        let vertexText   = try .stageText(desc.shaders.glslVertex)
        let fragmentText = try .stageText(desc.shaders.glslFragment)
        var vertex       = try .loadStage(.stageSource(vertexText, .Vertex, "vertex"))
        var fragment     = try .loadStage(.stageSource(fragmentText, .Fragment, "fragment"))

        // Fragment inputs take the locations of the vertex outputs of the same name.
        let vertexStage = try Vulkan.Shader.Reflection.parse(vertex.toSlice())
        var locations: Array!{Vulkan.Shader.LocationAssignment}
        for output in vertexStage.outputs
        {
            locations.add(Vulkan.Shader.LocationAssignment{output.name, output.location})
        }

        try Vulkan.Shader.Remap{inputs: locations.toSlice()}.apply(fragment.toSlice())
        let stages: [2] Vulkan.Shader.Reflection = [vertexStage, try Vulkan.Shader.Reflection.parse(fragment.toSlice())]
        try VulkanDevice.checkBindings(stages)

        let result = try .makePipeline(desc)
        defer #fail .pipelines.release(result)
        try parseStage(vertex.toSlice(), ref result.vertex, ref result.vertexEntry, ref .counters)
        try parseStage(fragment.toSlice(), ref result.fragment, ref result.fragmentEntry, ref .counters)
        readFragmentTraits(result)
        return {.pipelines.idOf(result)}
    }

    // Compiles the stage of a compute pipeline and creates it.
    mtd createCompute(desc: ComputePipelineDesc)->PipelineHandle fail
    {
        if desc.pushConstantBytes > MaxPushConstantBytes
        {
            fail Errors.BadParameterError{"the push constants of the pipeline exceed the largest block the device takes"}
        }

        let text  = try .stageText(desc.shaders.glslCompute)
        let words = try .loadStage(.stageSource(text, .Compute, "compute"))
        let stage = try Vulkan.Shader.Reflection.parse(words.toSlice())
        let stages: [1] Vulkan.Shader.Reflection = [stage]
        try VulkanDevice.checkBindings(stages)

        let result = .pipelines.take()
        defer #fail .pipelines.release(result)
        result.compute   = true
        result.pushBytes = desc.pushConstantBytes
        try parseStage(words.toSlice(), ref result.compiled, ref result.compiledEntry, ref .counters)
        return {.pipelines.idOf(result)}
    }
}
