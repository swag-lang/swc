#global internal

using Core, Core.Math

// What the workgroups of a mesh pipeline may reach on a CPU device: the largest values that Vulkan
// devices commonly report, not a limit of the interpreter.
const CpuMeshVertices      = 256_u32
const CpuMeshPrimitives    = 256_u32
const CpuMeshInvocations   = 128_u32
const CpuMeshPayloadBytes  = 16384_u32
const CpuMeshGroups        = 65535_u32
const CpuMeshTotalGroups   = 1_u64 << 22
const CpuMeshBatchVertices = 65536_u64     // Vertices that a draw collects before it rasterizes them.

// The primitives of consecutive mesh workgroups of a draw, on their way to the rasterizer.
//
// They wait together, so that a draw of many small workgroups is cut into bands as one draw.
struct CpuMeshBatch
{
    state:    SoftGpu.RasterState
    vertices: Array!{SoftGpu.VertexOutput}
    indices:  Array!{u32}
    outputs:  SoftGpu.Spirv.MeshOutputs     // What the last workgroup emitted.
}

// Mesh pipelines, whose task and mesh stages replace the vertex stage.
impl CpuDevice
{
    // Reports the mesh shaders among the features of the device.
    mtd describeMesh()
    {
        with ref .caps
        {
            .meshShaders                 = true
            .maxMeshOutputVertices       = CpuMeshVertices
            .maxMeshOutputPrimitives     = CpuMeshPrimitives
            .maxMeshWorkGroupInvocations = CpuMeshInvocations
            .maxTaskWorkGroupInvocations = CpuMeshInvocations
            .maxTaskPayloadBytes         = CpuMeshPayloadBytes
            .maxMeshTaskGroups           = CpuMeshGroups
        }
    }

    // Returns one task or mesh stage of Prism GLSL as the device compiles it: the text that a Vulkan
    // device compiles, so both find it under the same key.
    mtd meshStageText(text: string)->String fail
    {
        var prelude = String.from("#version 450\n#extension GL_EXT_mesh_shader : require\n")
        prelude += VulkanPrelude
        prelude += VulkanImagePrelude
        return vulkanSource(text, prelude)
    }

    // Compiles the stages of a mesh pipeline and creates it.
    mtd createMesh(desc: PipelineDesc)->PipelineHandle fail
    {
        if desc.attributes.count
        {
            fail Errors.BadParameterError{"a mesh pipeline reads no vertex attribute"}
        }

        let name = desc.shaders.name
        var task: Array!{u32}
        if desc.shaders.glslTask.count
        {
            let taskText = try .meshStageText(desc.shaders.glslTask)
            task = try .loadStage(.stageSource(taskText, .Task, "task"), name)
        }

        let meshText     = try .meshStageText(desc.shaders.glslMesh)
        let fragmentText = try .stageText(desc.shaders.glslFragment)
        var mesh         = try .loadStage(.stageSource(meshText, .Mesh, "mesh"), name)
        var fragment     = try .loadStage(.stageSource(fragmentText, .Fragment, "fragment"), name)

        // Fragment inputs take the locations of the mesh outputs of the same name.
        let meshStage = try Vulkan.Shader.Reflection.parse(mesh.toSlice())
        var locations: Array!{Vulkan.Shader.LocationAssignment}
        for output in meshStage.outputs
        {
            locations.add(Vulkan.Shader.LocationAssignment{output.name, output.location})
        }

        try Vulkan.Shader.Remap{inputs: locations.toSlice()}.apply(fragment.toSlice())
        let fragmentWords = fragment.toSlice()
        var stages: Array!{Vulkan.Shader.Reflection}
        if task.count
        {
            stages.add(try Vulkan.Shader.Reflection.parse(task.toSlice()))
        }

        stages.add(meshStage)
        stages.add(try Vulkan.Shader.Reflection.parse(fragmentWords))
        try VulkanDevice.checkBindings(stages.toSlice())

        let result = try .makePipeline(desc)
        defer #fail .pipelines.release(result)
        result.meshed = true
        if task.count
        {
            result.tasked = true
            try parseStage(task.toSlice(), ref result.task, ref result.taskEntry, ref .counters, .checkShaders)
            try checkMeshGroup("task", ref result.task.entryPoints[result.taskEntry])
        }

        try parseStage(mesh.toSlice(), ref result.mesh, ref result.meshEntry, ref .counters, .checkShaders)
        try parseStage(fragmentWords, ref result.fragment, ref result.fragmentEntry, ref .counters, .checkShaders)
        let meshPoint = ref result.mesh.entryPoints[result.meshEntry]
        try checkMeshGroup("mesh", meshPoint)
        try checkMeshInterface(meshPoint, ref result.fragment.entryPoints[result.fragmentEntry])
        let traits = scanStage(fragmentWords)
        result.fragmentPure = not traits.stores and not traits.atomics
        result.fragmentWords.add(fragmentWords)
        readFragmentTraits(result)
        return {.pipelines.idOf(result)}
    }

    // Checks the workgroup of a task or mesh stage against the features of the device. The compiler
    // bounds the vertices and the primitives of a mesh stage already.
    func checkMeshGroup(stage: string, entry: *const SoftGpu.Spirv.EntryPoint) fail
    {
        let size = entry.localSize
        if cast(u64, size[0]) * size[1] * size[2] > CpuMeshInvocations
        {
            fail Errors.BadParameterError{Errors.mkString(Format.toString("a % workgroup has more than % invocations", stage, CpuMeshInvocations))}
        }

        if entry.payloadWords() * 4 > CpuMeshPayloadBytes
        {
            fail Errors.BadParameterError{Errors.mkString(Format.toString("the payload of a % stage exceeds % bytes", stage, CpuMeshPayloadBytes))}
        }
    }

    // Checks that the fragment stage reads once per primitive what the mesh stage gives once per
    // primitive, and nothing else, and that it finds the primitive ids that it reads.
    func checkMeshInterface(mesh, fragment: *const SoftGpu.Spirv.EntryPoint) fail
    {
        if fragment.readsPrimitiveId and not mesh.writesPrimitiveId
        {
            fail Errors.BadParameterError{"the fragment stage reads gl_PrimitiveID, which the mesh stage does not write"}
        }

        for input in fragment.inputs
        {
            for output in mesh.outputs where output.location == input.location and output.perPrimitive != input.perPrimitive
            {
                fail Errors.BadParameterError{Errors.mkString(Format.toString("location % is per primitive in one of the mesh and fragment stages only", input.location))}
            }
        }
    }
}

impl CpuEncoder
{
    // Checks that the device runs a mesh draw, and the buffers that the draw reads.
    mtd validateMeshDraw(command: Command) fail
    {
        if not .device.caps.meshShaders
        {
            fail Errors.BadParameterError{"the CPU device has no mesh shaders"}
        }

        if command.kind != .DrawMeshTasks
        {
            discard try .device.buffer(command.buffer)
        }

        if command.kind == .DrawMeshTasksIndirectCount
        {
            discard try .device.buffer(command.destination)
        }
    }

    // Runs a mesh draw, once for each record of an indirect one.
    mtd drawMesh(command: Command) fail
    {
        if command.kind == .DrawMeshTasks
        {
            .device.counters.draws += 1
            try .drawMeshGrid(command.groups, 0)
            return
        }

        var count = command.count
        if command.kind == .DrawMeshTasksIndirectCount
        {
            let words = try readWords(try .device.buffer(command.destination), command.countOffset, 1)
            count = Math.min(count, words[0])
        }

        let buffer = try .device.buffer(command.buffer)
        for record in count
        {
            let words = try readWords(buffer, command.offset + cast(u64, record) * command.stride, 3)
            .device.counters.draws += 1
            try .drawMeshGrid([words[0], words[1], words[2]], record)
        }
    }

    // Fails when a grid of workgroups exceeds what the device reports.
    func checkMeshGrid(grid: [3] u32) fail
    {
        if grid[0] > CpuMeshGroups or
           grid[1] > CpuMeshGroups or
           grid[2] > CpuMeshGroups or
           cast(u64, grid[0]) * grid[1] * grid[2] > CpuMeshTotalGroups
        {
            fail Errors.BadParameterError{Errors.mkString(Format.toString("a mesh draw launches % by % by % workgroups, more than the device takes", grid[0], grid[1], grid[2]))}
        }
    }

    // Runs the task stage of the bound pipeline, or its mesh stage when it has none, on a grid of
    // workgroups, and draws what the mesh workgroups emit, in the order of the workgroups.
    mtd drawMeshGrid(grid: [3] u32, drawIndex: u32) fail
    {
        if not .pass.active
        {
            fail Errors.BadParameterError{"a draw runs outside a pass"}
        }

        if not .pipeline or not .pipeline.meshed
        {
            fail Errors.BadParameterError{"a mesh draw has no mesh pipeline"}
        }

        try checkMeshGrid(grid)
        let pipeline    = .pipeline
        var bindings    = .bindings()
        let bindingsItf = cast(SoftGpu.Spirv.IBindings, ref bindings)
        var batch       = CpuMeshBatch{state: .rasterState(pipeline)}
        switch pipeline.mesh.entryPoints[pipeline.meshEntry].meshTopology
        {
        case .Points:    batch.state.topology = .PointList
        case .Lines:     batch.state.topology = .LineList
        case .Triangles: batch.state.topology = .TriangleList
        }

        pipeline.primitiveIds.clear()
        if not pipeline.tasked
        {
            try .runMeshGrid(ref batch, grid, drawIndex, null, bindingsItf)
            try .flushMesh(ref batch, bindingsItf)
            return
        }

        let entry = ref pipeline.task.entryPoints[pipeline.taskEntry]
        var launched: SoftGpu.Spirv.TaskOutputs
        for z in grid[2]
        {
            for y in grid[1]
            {
                for x in grid[0]
                {
                    pipeline.task.runTask(entry, bindingsItf, {grid: grid, group: [x, y, z], drawIndex: drawIndex}, ref launched)
                    try checkMeshGrid(launched.grid)
                    try .runMeshGrid(ref batch, launched.grid, drawIndex, ref launched, bindingsItf)
                }
            }
        }

        try .flushMesh(ref batch, bindingsItf)
    }

    // Runs the mesh stage of the bound pipeline on a grid of workgroups, with the payload of the task
    // workgroup that launched it, and adds what they emit to `batch`.
    mtd runMeshGrid(batch: *CpuMeshBatch, grid: [3] u32, drawIndex: u32, task: maybe *const SoftGpu.Spirv.TaskOutputs, bindings: SoftGpu.Spirv.IBindings) fail
    {
        let pipeline = unwrap .pipeline
        let entry    = ref pipeline.mesh.entryPoints[pipeline.meshEntry]
        for z in grid[2]
        {
            for y in grid[1]
            {
                for x in grid[0]
                {
                    pipeline.mesh.runMesh(entry, bindings, {grid: grid, group: [x, y, z], drawIndex: drawIndex}, task, ref batch.outputs)
                    addMeshlet(pipeline, entry, batch)
                    if batch.vertices.count >= CpuMeshBatchVertices
                    {
                        try .flushMesh(batch, bindings)
                    }
                }
            }
        }
    }

    // Adds what a mesh workgroup emitted to `batch`.
    //
    // The rasterizer takes the flat varyings, the layer and the viewport of a primitive from its first
    // vertex. A primitive that has values of its own therefore gets a first vertex of its own, which carries them.
    func addMeshlet(pipeline: *CpuPipeline, entry: *const SoftGpu.Spirv.EntryPoint, batch: *CpuMeshBatch)
    {
        let first = cast(u32, batch.vertices.count)
        for ref vertex in batch.outputs.vertices
        {
            var result: SoftGpu.VertexOutput
            result.position  = {vertex.position[0], vertex.position[1], vertex.position[2], vertex.position[3]}
            result.pointSize = vertex.pointSize
            for location in SoftGpu.Raster.MaxVaryings
            {
                result.varyings[location] = varyingOf(vertex.varyings, location)
            }

            batch.vertices.add(result)
        }

        // The locations that the primitives give.
        var perPrimitive = 0_u32
        for output in entry.outputs where output.perPrimitive and output.location < SoftGpu.Raster.MaxVaryings
        {
            perPrimitive |= 1_u32 << output.location
        }

        let corners = cast(u32, entry.meshTopology) + 1
        for ref primitive in batch.outputs.primitives where not primitive.culled
        {
            for corner in corners
            {
                batch.indices.add(first + primitive.vertices[corner])
            }

            pipeline.primitiveIds.add(primitive.primitiveId)
            if not perPrimitive and not primitive.layer and not primitive.viewportIndex
            {
                continue
            }

            var leading = batch.vertices[first + primitive.vertices[0]]
            leading.layer         = primitive.layer
            leading.viewportIndex = primitive.viewportIndex
            for location in SoftGpu.Raster.MaxVaryings where (perPrimitive & (1_u32 << location)) != 0
            {
                leading.varyings[location] = varyingOf(primitive.varyings, location)
            }

            batch.indices[batch.indices.count - corners] = cast(u32, batch.vertices.count)
            batch.vertices.add(leading)
        }
    }

    // Returns the four words at `location` of the outputs `varyings`, as the rasterizer takes them.
    func varyingOf(varyings: [..] const u32, location: u32)->Vector4
    {
        let first = location * 4
        return {cast #bit (f32, varyings[first]), cast #bit (f32, varyings[first + 1]),
                cast #bit (f32, varyings[first + 2]), cast #bit (f32, varyings[first + 3])}
    }

    // Rasterizes the primitives of `batch` and empties it.
    mtd flushMesh(batch: *CpuMeshBatch, bindings: SoftGpu.Spirv.IBindings) fail
    {
        let pipeline = unwrap .pipeline
        defer
        {
            batch.vertices.clear()
            batch.indices.clear()
            pipeline.primitiveIds.clear()
        }

        if not batch.indices.count
        {
            return
        }

        var attachments = .attachments()
        let vertices    = batch.vertices.toSlice()
        let indices     = batch.indices.toSlice()
        let bands       = .bandCount(ref batch.state, vertices, indices)
        if bands > 1
        {
            try .drawBands(ref batch.state, vertices, indices, ref attachments, bindings, bands)
            return
        }

        var runner = CpuFragmentRunner{module: ref pipeline.fragment, entry: ref pipeline.fragment.entryPoints[pipeline.fragmentEntry],
                                       bindings: bindings, count: pipeline.varyingCount, primitiveIds: pipeline.primitiveIds.toSlice()}
        try SoftGpu.Raster.drawIndexed(ref batch.state, vertices, indices, ref attachments, cast(SoftGpu.IFragmentRunner, ref runner))
    }
}
