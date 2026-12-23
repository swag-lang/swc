#global internal

using Core

// Vertex shader locations the CPU device carries from a vertex attribute to the shader.
const CpuMaxLocations = 16_u32

// A pipeline of a [[Prism.CpuDevice]]: the parsed SPIR-V of its stages and the fixed-function
// state of its description.
struct CpuPipeline
{
    name:       String     // Name of the shaders in errors.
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

    vertex:        SoftGpu.Spirv.Module
    vertexEntry:   u32     // Index of the entry point `main` among those of the module.
    vertexWords:   Array!{u32}
    vertexPure:    bool     // The vertex stage writes only its outputs and its private memory.
    vertexCopies:  Array!{SoftGpu.Spirv.Module}
    fragment:      SoftGpu.Spirv.Module
    fragmentEntry: u32

    // What a draw needs to shade bands of rows at the same time: the module runs one entry at a time,
    // so each band after the first has a module of its own, decoded from the same words.
    fragmentWords:  Array!{u32}
    fragmentPure:   bool     // The fragment stage writes only its outputs and its private memory.
    fragmentCopies: Array!{SoftGpu.Spirv.Module}
    compiled:       SoftGpu.Spirv.Module     // The compute stage of a compute pipeline.
    compiledEntry:  u32

    // The compute stage run in several modules, as the fragment stage is, when it has no atomic.
    compiledWords:  Array!{u32}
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
    stores:  bool     // Writes a buffer or an image, or something the scan cannot place.
    atomics: bool     // Executes an atomic, whose result depends on the order of the invocations.
}

// Where the CPU device turns GLSL into the modules SoftGpu runs.
//
// The stages are the Prism GLSL of the Vulkan device, with the same version line and prelude, and
// the same SPIR-V: compiled from the GLSL, or found in a cook tier. The set and binding numbers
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
    mtd loadStage(source: Vulkan.Shader.Source, name: string)->Array!{u32} fail
    {
        var clock: Time.Stopwatch
        clock.start()
        defer .counters.loadMicros += clock.elapsedMicroseconds()
        var cooked = .shaderCache.cook(source)
        if cooked.origin == .Missing
        {
            fail shaderStageError(name, source.stage, cooked.error)
        }

        return #move cooked.words
    }

    // Parses the words of a stage into a module and finds its entry point.
    func parseStage(words: [..] const u32, module: *SoftGpu.Spirv.Module, entry: *u32, counters: *CpuDeviceStats, checked: bool) fail
    {
        var clock: Time.Stopwatch
        clock.start()
        defer counters.parseMicros += clock.elapsedMicroseconds()
        deref module = try SoftGpu.Spirv.Module.parse(words, checked)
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

    // Fails when a shader did something undefined since the last call, with every fault it met.
    mtd failOnFaults() fail
    {
        var text: String
        for pipeline in .pipelines.live()
        {
            takeFaults(ref text, pipeline.name, ref pipeline.vertex)
            takeFaults(ref text, pipeline.name, ref pipeline.fragment)
            takeFaults(ref text, pipeline.name, ref pipeline.compiled)
            takeFaults(ref text, pipeline.name, ref pipeline.task)
            takeFaults(ref text, pipeline.name, ref pipeline.mesh)
            for ref module in pipeline.vertexCopies
            {
                takeFaults(ref text, pipeline.name, module)
            }

            for ref module in pipeline.fragmentCopies
            {
                takeFaults(ref text, pipeline.name, module)
            }

            for ref module in pipeline.compiledCopies
            {
                takeFaults(ref text, pipeline.name, module)
            }
        }

        if not text.isEmpty()
        {
            fail ShaderFaultError{Errors.mkString(text)}
        }
    }

    // Appends the faults of `module` to `text`, one per line, and forgets them. The modules that share
    // the work of a stage often meet the same one: a line that `text` holds is not repeated.
    func takeFaults(text: *String, name: string, module: *SoftGpu.Spirv.Module)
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
            let opcode = head & 0xFFFF
            if count == 0 or at + count > words.count
            {
                result.stores  = true
                result.atomics = true
                return result
            }

            // Extended instructions, the atomics and the image pointers they use: nothing a stage may
            // rely on running once, or in a given order. A ray query only changes its own variable.
            let ray = SoftGpu.Spirv.isRayOp(opcode) or
                      opcode == cast(u32, SoftGpu.Spirv.SpvOp.TypeRayQueryKHR) or
                      opcode == cast(u32, SoftGpu.Spirv.SpvOp.TypeAccelerationStructureKHR)
            if (opcode >= 4000 and not ray) or
               (opcode >= 227 and opcode <= 242) or
               opcode == 318 or
               opcode == 319 or
               opcode == 60
            {
                result.atomics = true
                result.stores  = true
            }

            switch opcode
            {
            case 32:

                // OpTypePointer: result id, storage class.
                if words[at + 1] < typeClass.count
                {
                    typeClass[words[at + 1]] = cast(u8, Math.min(words[at + 2], 254))
                }

            case 59, 65, 66, 67, 70, 55, 83, 169, 245:

                // Variable, access chains, parameter, copy, select, phi: result type, result id.
                if count >= 3 and words[at + 1] < typeClass.count and words[at + 2] < valueClass.count
                {
                    valueClass[words[at + 2]] = typeClass[words[at + 1]]
                }

            case 99:

                // OpImageWrite.
                result.stores = true

            case 62, 63, 64:

                // OpStore, OpCopyMemory, OpCopyMemorySized: only to outputs, private and function memory.
                let target = words[at + 1]
                if target >= valueClass.count
                {
                    result.stores = true
                }
                else
                {
                    let storage = valueClass[target]
                    if storage != 3 and storage != 6 and storage != 7
                    {
                        result.stores = true
                    }
                }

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
            .name            = desc.shaders.name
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
        try desc.shaders.checkName()
        if desc.pushConstantBytes > MaxPushConstantBytes
        {
            fail Errors.BadParameterError{"the push constants of the pipeline exceed the largest block the device takes"}
        }

        if desc.shaders.glslMesh.count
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

        let vertexText   = try .stageText(desc.shaders.glslVertex)
        let fragmentText = try .stageText(desc.shaders.glslFragment)
        var vertex       = try .loadStage(.stageSource(vertexText, .Vertex, "vertex"), desc.shaders.name)
        var fragment     = try .loadStage(.stageSource(fragmentText, .Fragment, "fragment"), desc.shaders.name)
        let vertexWords  = vertex.toSlice()

        // Fragment inputs take the locations of the vertex outputs of the same name.
        let vertexStage = try Vulkan.Shader.Reflection.parse(vertexWords)
        var locations: Array!{Vulkan.Shader.LocationAssignment}
        for output in vertexStage.outputs
        {
            locations.add(Vulkan.Shader.LocationAssignment{output.name, output.location})
        }

        try Vulkan.Shader.Remap{inputs: locations.toSlice()}.apply(fragment.toSlice())
        let fragmentWords = fragment.toSlice()
        let stages: [2] Vulkan.Shader.Reflection = [vertexStage, try Vulkan.Shader.Reflection.parse(fragmentWords)]
        try VulkanDevice.checkBindings(stages)

        let result = try .makePipeline(desc)
        defer #fail .pipelines.release(result)
        try parseStage(vertexWords, ref result.vertex, ref result.vertexEntry, ref .counters, .checkShaders)
        let vertexTraits = scanStage(vertexWords)
        result.vertexPure = not vertexTraits.stores and not vertexTraits.atomics
        result.vertexWords.add(vertexWords)
        try parseStage(fragmentWords, ref result.fragment, ref result.fragmentEntry, ref .counters, .checkShaders)
        let traits = scanStage(fragmentWords)
        result.fragmentPure = not traits.stores and not traits.atomics
        result.fragmentWords.add(fragmentWords)
        readFragmentTraits(result)
        return {.pipelines.idOf(result)}
    }

    // Compiles the stage of a compute pipeline and creates it.
    mtd createCompute(desc: ComputePipelineDesc)->PipelineHandle fail
    {
        try desc.shaders.checkName()
        if desc.pushConstantBytes > MaxPushConstantBytes
        {
            fail Errors.BadParameterError{"the push constants of the pipeline exceed the largest block the device takes"}
        }

        let text  = try .stageText(desc.shaders.glslCompute)
        let words = try .loadStage(.stageSource(text, .Compute, "compute"), desc.shaders.name)
        return try .createComputeOf(desc, words.toSlice())
    }

    // Creates a compute pipeline that runs the SPIR-V `stageWords`.
    mtd createComputeOf(desc: ComputePipelineDesc, stageWords: [..] const u32)->PipelineHandle fail
    {
        let stage = try Vulkan.Shader.Reflection.parse(stageWords)
        let stages: [1] Vulkan.Shader.Reflection = [stage]
        try VulkanDevice.checkBindings(stages)

        let result = .pipelines.take()
        defer #fail .pipelines.release(result)
        result.name      = desc.shaders.name
        result.compute   = true
        result.pushBytes = desc.pushConstantBytes
        try parseStage(stageWords, ref result.compiled, ref result.compiledEntry, ref .counters, .checkShaders)
        result.compiledSplits = not scanStage(stageWords).atomics
        result.compiledWords.add(stageWords)
        return {.pipelines.idOf(result)}
    }
}
