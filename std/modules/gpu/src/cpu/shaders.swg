#global internal

using Core

// Vertex shader locations the CPU device carries from a vertex attribute to the shader.
const CpuMaxLocations = 16_u32

// A pipeline of a [[Gpu.CpuDevice]]: the parsed SPIR-V of its stages and the fixed-function
// state of its description.
struct CpuPipeline
{
    name:       String     // Name of the shaders in errors.
    live:       bool
    handleId:   u64
    compute:    bool

    // The state of a graphics pipeline.
    cullMode:        CullMode
    frontFace:       FrontFace
    topology:        PrimitiveTopology
    depthTest:       bool
    depthWrite:      bool
    depthCompare:    CompareOp
    colorWriteMasks: [MaxColorImages] ColorWriteMask
    alphaToCoverage: bool
    blend:           BlendMode
    depthBias:       f32
    slopeBias:       f32
    attributes:      Array!{VertexAttribute}
    pushBytes:       u32

    vertex:        SoftGpu.Spirv.Module
    vertexEntry:   u32     // Index of the entry point of the stage among those of the module.
    vertexWords:   StageWords
    vertexPure:    bool     // The vertex stage writes only its outputs and its private memory.
    vertexCopies:  Array!{SoftGpu.Spirv.Module}
    fragment:      SoftGpu.Spirv.Module
    fragmentEntry: u32

    // What a draw needs to shade bands of rows at the same time: the module runs one entry at a time,
    // so each band after the first has a module of its own, decoded from the same words.
    fragmentWords:  StageWords
    fragmentPure:   bool     // The fragment stage writes only its outputs and its private memory.
    fragmentCopies: Array!{SoftGpu.Spirv.Module}
    compiled:       SoftGpu.Spirv.Module     // The compute stage of a compute pipeline.
    compiledEntry:  u32

    // The compute stage run in several modules, as the fragment stage is, when it has no atomic.
    compiledWords:  StageWords
    compiledSplits: bool
    compiledCopies: Array!{SoftGpu.Spirv.Module}

    // What the fragment stage asks of the rasterizer.
    varyingCount:      u32
    flatMask:          u32
    noPerspectiveMask: u32
    centroidMask:      u32
    writesDepth:       bool
    mayDiscard:        bool
    earlyTests:        bool
    sampleShading:     bool

    // The task and mesh stages of a mesh pipeline, which has no vertex stage, see mesh.swg.
    meshed:       bool
    tasked:       bool     // The pipeline has a task stage.
    task:         SoftGpu.Spirv.Module
    taskEntry:    u32
    mesh:         SoftGpu.Spirv.Module
    meshEntry:    u32
    primitiveIds: Array!{u32}     // `gl_PrimitiveID` of the primitives that the mesh draw in progress hands to the rasterizer.
}

// What a stage does besides computing its outputs, read from its SPIR-V.
struct CpuStageTraits
{
    stores:  bool     // Writes a buffer or an image, by an atomic too, or something the scan cannot place.
    atomics: bool     // Executes an atomic, whose result depends on the order of the invocations.
}

// Where the CPU device turns the stages of a pipeline into the modules SoftGpu runs.
//
// The stages are those of the Vulkan device, with the same SPIR-V: compiled from their text, or found
// in a cook tier. The set and binding numbers come from the SPIR-V: set zero, binding zero for the
// texture table, one for the samplers, two for the storage buffers, three for the storage images. This
// file and `bindings.swg` are the only ones that know it.
impl CpuDevice
{
    // Returns the SPIR-V of `request`: that of a function of the program, or found in a tier, else
    // compiled on the calling thread.
    mtd loadStage(request: StageRequest, name: string)->StageWords fail
    {
        if request.code
        {
            return {code: request.code}
        }

        var clock: Time.Stopwatch
        clock.start()
        defer .counters.loadMicros += clock.elapsedMicroseconds()
        var cooked = .shaderCache?.cookStage(request.source) orelse missingShaderStore()
        if cooked.origin == .Missing
        {
            fail shaderStageError(name, request.source.stage, cooked.error)
        }

        return {owned: #move cooked.words}
    }

    // Parses the words of a stage into a module and finds its entry point, `name`.
    func parseStage(words: [..] const u32, name: string, module: *SoftGpu.Spirv.Module, entry: *u32, counters: *CpuDeviceStats, checked: bool) fail
    {
        var clock: Time.Stopwatch
        clock.start()
        defer counters.parseMicros += clock.elapsedMicroseconds()
        deref module = try SoftGpu.Spirv.Module.parse(words, checked)
        for point, index in module.entryPoints
        {
            if point.name == name
            {
                deref entry = cast(u32, index)
                return
            }
        }

        fail Errors.BadParameterError{Errors.mkString(Format.toString("a shader stage has no entry point named %", name))}
    }

    // Fails when a shader did something undefined since the last call, with every fault it met.
    mtd failOnFaults() fail
    {
        var text: String
        for pipeline in .pipelines.live()
        {
            takeStageFaults(ref text, pipeline.name, ref pipeline.vertex, pipeline.vertexCopies.toSlice())
            takeStageFaults(ref text, pipeline.name, ref pipeline.fragment, pipeline.fragmentCopies.toSlice())
            takeStageFaults(ref text, pipeline.name, ref pipeline.compiled, pipeline.compiledCopies.toSlice())
            takeStageFaults(ref text, pipeline.name, ref pipeline.task, [])
            takeStageFaults(ref text, pipeline.name, ref pipeline.mesh, [])
        }

        if not text.isEmpty()
        {
            fail ShaderFaultError{Errors.mkString(text)}
        }
    }

    // Appends the faults of a stage to `text`: those of its module, then of the copies that share its work.
    func takeStageFaults(text: *String, name: string, module: *SoftGpu.Spirv.Module, copies: [..] SoftGpu.Spirv.Module)
        where ends module.machine.faults
    {
        takeFaults(text, name, module)
        for ref copy in copies
        {
            takeFaults(text, name, copy)
        }
    }

    // Appends the faults of `module` to `text`, one per line, and forgets them. The modules that share
    // the work of a stage often meet the same one: a line that `text` holds is not repeated.
    func takeFaults(text: *String, name: string, module: *SoftGpu.Spirv.Module)
        where ends module.machine.faults
    {
        for ref fault in module.faults()
        {
            let line = Format.toString("shader '%' (%): %", name, fault.stage, fault.message())
            if text.contains(line.toString())
            {
                continue
            }

            if not text.isEmpty()
            {
                text.append("\n")
            }

            text.append(line.toString())
        }

        module.clearFaults()
    }

    // Reads what a stage does besides computing its outputs: whether it writes shared memory or
    // executes an atomic, so that its invocations can or cannot run in any order, or at the same time.
    func scanStage(words: [..] const u32)->CpuStageTraits
    {
        using SoftGpu.Spirv
        var result: CpuStageTraits
        if words.count < 5 or words[3] == 0 or words[3] > 4_000_000
        {
            result.stores  = true
            result.atomics = true
            return result
        }

        // Storage class of each pointer type, then of each value that is a pointer; 255 for none.
        var typeClass:  Array!{u8}
        var valueClass: Array!{u8}
        typeClass.resize(words[3])
        valueClass.resize(words[3])
        typeClass.fill(255)
        valueClass.fill(255)

        var at = 5_u64
        while at < words.count
        {
            let head   = words[at]
            let count  = head >> 16
            let opcode = cast(SpvOp, head & 0xFFFF)
            if count == 0 or at + count > words.count
            {
                result.stores  = true
                result.atomics = true
                return result
            }

            // Extended instructions, the atomics and the image pointers they use: nothing a stage may
            // rely on running once, or in a given order. A ray query only changes its own variable.
            let ray = SoftGpu.Spirv.isRayOp(opcode) or
                      opcode == SpvOp.TypeRayQueryKHR or
                      opcode == SpvOp.TypeAccelerationStructureKHR
            if (cast(u32, opcode) >= 4000 and not ray) or
               (opcode >= SpvOp.AtomicLoad and opcode <= SpvOp.AtomicXor) or
               opcode == SpvOp.ImageTexelPointer
            {
                result.atomics = true
                result.stores  = true
            }

            switch opcode
            {
            case SpvOp.TypePointer:
                if words[at + 1] < typeClass.count
                {
                    typeClass[words[at + 1]] = cast(u8, Math.min(words[at + 2], 254))
                }

            // What gives a pointer: its type, then its id.
            case SpvOp.Variable, SpvOp.AccessChain, SpvOp.InBoundsAccessChain,
                 SpvOp.PtrAccessChain, SpvOp.InBoundsPtrAccessChain,
                 SpvOp.FunctionParameter, SpvOp.CopyObject, SpvOp.Select, SpvOp.Phi:
                if count >= 3 and words[at + 1] < typeClass.count and words[at + 2] < valueClass.count
                {
                    valueClass[words[at + 2]] = typeClass[words[at + 1]]
                }

            case SpvOp.ImageWrite:
                result.stores = true

            case SpvOp.Store, SpvOp.CopyMemory, SpvOp.CopyMemorySized:
                let target = words[at + 1]
                result.stores = result.stores or
                                target >= valueClass.count or
                                not SoftGpu.Spirv.isLocalStorage(cast(SoftGpu.Spirv.SpvStorage, valueClass[target]))

            default:
                break
            }

            at += count
        }

        return result
    }

    // Reads what the fragment stage of a pipeline asks of the rasterizer.
    func readFragmentTraits(pipeline: *CpuPipeline)
    {
        let entry = ref pipeline.fragment.entryPoints[pipeline.fragmentEntry]
        pipeline.varyingCount      = 0
        pipeline.flatMask          = 0
        pipeline.noPerspectiveMask = 0
        pipeline.centroidMask      = 0
        pipeline.sampleShading     = entry.readsSampleId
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

            pipeline.sampleShading = pipeline.sampleShading or input.perSample
        }

        pipeline.writesDepth = entry.writesDepth
        pipeline.mayDiscard  = entry.discards or entry.usesSampleMask
        pipeline.earlyTests  = entry.earlyFragmentTests
    }

    // Returns the SPIR-V of the fragment stage of `desc`.
    mtd loadFragment(desc: PipelineDesc)->StageWords fail
    {
        var text: String
        let stage = wholeStage(try requiredStage(desc.shaders.fragment), ref text)
        return try .loadStage(stageRequest(stage, .Fragment, "fragment"), desc.shaders.name)
    }

    // Gives a pipeline its fragment stage, which starts at the function `entryPoint`.
    mtd setFragment(pipeline: *CpuPipeline, words: #move StageWords, entryPoint: string) fail
        where ends pipeline.fragmentWords
    {
        try parseStage(words.toSlice(), entryPoint, ref pipeline.fragment, ref pipeline.fragmentEntry, ref .counters, .checkShaders)
        pipeline.fragmentPure  = not scanStage(words.toSlice()).stores
        pipeline.fragmentWords = #move words
        readFragmentTraits(pipeline)
    }

    // Creates the record of a pipeline with the fixed-function state of `desc`.
    mtd makePipeline(desc: PipelineDesc)->*CpuPipeline fail
        where ends .pipelines
    {
        let result = try .pipelines.take()
        with result
        {
            .name            = desc.shaders.name
            .cullMode        = desc.cullMode
            .frontFace       = desc.frontFace
            .topology        = desc.topology
            .depthTest       = desc.depthTest
            .depthWrite      = desc.depthWrite
            .depthCompare    = desc.depthCompare
            for index in MaxColorImages
            {
                .colorWriteMasks[index] = desc.writtenChannels(index)
            }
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
    mtd createGraphics(given: PipelineDesc)->PipelineHandle fail
    {
        let desc = try given.resolved()
        if not desc.shaders.mesh.isEmpty()
        {
            if .caps.meshShaders
            {
                return try .createMesh(desc)
            }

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

        var vertexText: String
        let vertexStage = wholeStage(try requiredStage(desc.shaders.vertex), ref vertexText)
        var vertex      = try .loadStage(stageRequest(vertexStage, .Vertex, "vertex"), desc.shaders.name)
        var fragment    = try .loadFragment(desc)
        try checkShaderFloat32Controls(vertex.toSlice(), .caps)
        try checkShaderFloat32Controls(fragment.toSlice(), .caps)
        let stages: [2] Vulkan.Shader.Reflection = [try Vulkan.Shader.Reflection.parse(vertex.toSlice()), try Vulkan.Shader.Reflection.parse(fragment.toSlice())]
        try VulkanDevice.checkBindings(stages)

        let result = try .makePipeline(desc)
        defer #fail .pipelines.release(result)
        try parseStage(vertex.toSlice(), stages[0].entryPoint, ref result.vertex, ref result.vertexEntry, ref .counters, .checkShaders)
        result.vertexPure  = not scanStage(vertex.toSlice()).stores
        result.vertexWords = #move vertex
        try .setFragment(result, #move fragment, stages[1].entryPoint)
        return {result.handleId}
    }

    // Compiles the stage of a compute pipeline and creates it.
    mtd createCompute(given: ComputePipelineDesc)->PipelineHandle fail
        where ends .pipelines
    {
        var text: String
        let desc  = try given.resolved()
        let stage = wholeStage(try requiredStage(desc.shaders.compute), ref text)
        return try .createComputeOf(desc, try .loadStage(stageRequest(stage, .Compute, "compute"), desc.shaders.name))
    }

    // Creates a compute pipeline that runs the SPIR-V `stageWords`.
    mtd createComputeOf(desc: ComputePipelineDesc, stageWords: #move StageWords)->PipelineHandle fail
        where ends .pipelines
    {
        try checkShaderFloat32Controls(stageWords.toSlice(), .caps)
        let stage = try Vulkan.Shader.Reflection.parse(stageWords.toSlice())
        let stages: [1] Vulkan.Shader.Reflection = [stage]
        try VulkanDevice.checkBindings(stages)

        let result = try .pipelines.take()
        defer #fail .pipelines.release(result)
        result.name      = desc.shaders.name
        result.compute   = true
        result.pushBytes = desc.pushConstantBytes
        try parseStage(stageWords.toSlice(), stage.entryPoint, ref result.compiled, ref result.compiledEntry, ref .counters, .checkShaders)
        result.compiledSplits = not scanStage(stageWords.toSlice()).atomics
        result.compiledWords  = #move stageWords
        return {result.handleId}
    }
}
