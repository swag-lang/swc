#global public

using Core

private struct ComputePipelineEntry
{
    shader:   *const Swag.ShaderCode
    pipeline: PipelineHandle
}

// Counts work managed by one [[Gpu.ComputeContext]].
struct ComputeContextStats
{
    public readonly
    {
        recordedDispatches: u64   // Dispatches recorded, including lists the caller submits.
        pipelinesCreated:   u64   // Pipelines created by the context.
        pipelineReuses:     u64   // Dispatches that reuse a context pipeline.
        uploadBytes:        u64   // Host bytes supplied by the synchronous buffer helpers.
        readbackBytes:      u64   // Bytes made available to the caller by those helpers.
        submissions:        u64   // Successful submissions by the synchronous buffer helpers.
        waits:              u64   // Waits attempted by those helpers.
    }
}

// Prepares and records compute dispatches on a borrowed [[Gpu.IDevice]] without a render target.
//
// Open once and use from one thread. Use [[Gpu.CommandList]] to order resources before and after the
// dispatch. Binding the descriptors, managing the submitted command lists and waiting for their
// tickets remain the caller's responsibility.
#[Swag.Opaque, Swag.NoCopy]
struct ComputeContext
{
    device:    maybe IDevice
    pipelines: Array!{ComputePipelineEntry}
    counters:  ComputeContextStats
}

impl ComputeContext
{
    // Returns a snapshot of the context's counters since it opened.
    //
    // Transfer counts describe host data handed to or returned by the helpers. Whether the driver
    // stages them or uses shared memory depends on the device. Raw caller submissions are separate.
    mtd const stats()->ComputeContextStats => .counters

    // Borrows a device until [[Gpu.ComputeContext.close]].
    mtd open(device: IDevice) fail
        where .device keeps device
    {
        if .device
        {
            fail Errors.BadParameterError{"The compute context is already open"}
        }

        if not device.features().compute
        {
            fail Errors.BadParameterError{"The device does not support compute pipelines"}
        }

        .device = device
    }

    // Releases the prepared pipelines. Retire command lists using them before closing the context.
    mtd close()
    {
        if let device = .device
        {
            for entry in .pipelines
            {
                device.destroyPipeline(entry.pipeline)
            }
        }

        deref me = {}
    }

    // Records a named compute function with its declared push constant type.
    //
    // See [[Gpu.ComputeContext.dispatchCode]] for the extent and resource contract.
    #[Swag.Macro]
    mtd dispatch!{T}(commands: *CommandList, entry: #code, push: T, width: u32, height: u32 = 1, depth: u32 = 1) fail
    {
        try .dispatchCode(commands, Swag.shaderOf(entry, T), push, width, height, depth)
    }

    // Records a shader to run over the given number of invocations in each dimension.
    //
    // The shader must be a compute stage, with a workgroup size for each dimension and a
    // push constant block of the size of `push`. Pass the same type as in the shader declaration.
    // The shader must skip trailing invocations when a workgroup crosses the extent.
    // Dimension zero leaves the list unchanged. On failure the list is unchanged.
    // The list copies the push constants. Keep the shader code alive and immutable until close.
    mtd dispatchCode!{T}(commands: *CommandList, shader: *const Swag.ShaderCode, push: T, width: u32, height: u32 = 1, depth: u32 = 1) fail
        where ends commands.commands
        where .pipelines keeps shader
    {
        if width == 0 or height == 0 or depth == 0
        {
            return
        }

        let device   = try .openedDevice()
        let groups   = try checkComputeDispatch(device.features(), shader, #sizeof(T), [width, height, depth])
        let pipeline = try .pipelineOf(shader)
        recordComputeDispatch(commands, pipeline, push, groups)
        .counters.recordedDispatches += 1
    }

    // Runs a named compute function over the elements of its only buffer.
    //
    // The buffer determines the 1D extent. The shader must skip trailing workgroup invocations.
    #[Swag.Macro]
    mtd dispatchToBuffer!{T, P}(entry: #code, values: [..] T,
                                bind: func||(Canvas.Elements!{T})->P) fail
    {
        try .dispatchBuffer(Swag.Shader.of!{P}(entry), values, bind, try computeOutputWidth(values.count))
    }

    // Runs a named compute function with the buffer binding produced by `bind`.
    //
    // See [[Gpu.ComputeContext.dispatchBuffer]] for the transfer and completion contract.
    #[Swag.Macro]
    mtd dispatchToBuffer!{T, P}(entry: #code, values: [..] T,
                                bind: func||(Canvas.Elements!{T})->P,
                                width: u32, height: u32 = 1, depth: u32 = 1) fail
    {
        try .dispatchBuffer(Swag.shaderOf(entry, P), values, bind, width, height, depth)
    }

    // Runs a compute shader with one read/write storage buffer and waits for the result.
    //
    // The device starts with a copy of `values`. Elements can be numbers, vectors or arrays of these.
    // The binding callback packs the returned buffer view into the shader's push constant type.
    // Constants or logical extents can be captured by
    // the callback. Empty data or extent returns without recording work. Success copies results
    // back to the caller. On failure, `values` retains its original content.
    mtd dispatchBuffer!{T, P}(shader: *const Swag.ShaderCode, values: [..] T,
                              bind: func||(Canvas.Elements!{T})->P,
                              width: u32, height: u32 = 1, depth: u32 = 1) fail
        where .pipelines keeps shader
        where waits
    {
        try .dispatchBufferBytes(shader, Slice.asMutableBytes(values), bind, width, height, depth)
    }

    // Runs a compute shader over packed bytes, binding those bytes as elements of `T` on the device.
    //
    // Use this for a packed pixel format whose host ownership is a byte slice. The byte count
    // must be a whole number of elements. As in [[Gpu.ComputeContext.dispatchBuffer]], the caller's
    // bytes are updated only after completion and readback.
    mtd dispatchBufferBytes!{T, P}(shader: *const Swag.ShaderCode, bytes: [..] u8,
                                   bind: func||(Canvas.Elements!{T})->P,
                                   width: u32, height: u32 = 1, depth: u32 = 1) fail
        where .pipelines keeps shader
        where waits
    {
        #assert(#sizeof(T) > 0)
        if bytes.count % #sizeof(T) != 0
        {
            fail Errors.BadParameterError{"The byte count is not a whole number of compute buffer elements"}
        }

        if bytes.count == 0 or width == 0 or height == 0 or depth == 0
        {
            return
        }

        let device   = try .openedDevice()
        let features = device.features()
        let groups   = try checkComputeDispatch(features, shader, #sizeof(P), [width, height, depth])
        discard try computeStorageSize(features, bytes.count, 1)
        let pipeline = try .pipelineOf(shader)

        try .dispatchOutput(device, pipeline, bytes, bind, groups, preserve: true)
    }

    // Runs a named compute function once per element of its output slice.
    //
    // The compiler verifies the binding's push constant type. The shader must skip any
    // trailing workgroup invocations. See [[Gpu.ComputeContext.dispatchTransform]] for the
    // source snapshot, resource ownership and readback contract.
    #[Swag.Macro]
    mtd transformBuffer!{S, T, P}(entry: #code, source: [..] const S, result: [..] T,
                                 bind: func||(Canvas.ConstElements!{S}, Canvas.Elements!{T})->P) fail
    {
        try .dispatchTransform(Swag.Shader.of!{P}(entry), source, result, bind, try computeOutputWidth(result.count))
    }

    // Runs a compute shader with a read-only input buffer and a separate output buffer.
    //
    // The device sees a snapshot of the input and starts with a zeroed output. The binding
    // callback builds the shader's push constants. Readback updates the output only on success.
    mtd dispatchTransform!{S, T, P}(shader: *const Swag.Shader.Code, source: [..] const S, result: [..] T,
                                   bind: func||(Canvas.ConstElements!{S}, Canvas.Elements!{T})->P,
                                   width: u32, height: u32 = 1, depth: u32 = 1) fail
        where .pipelines keeps shader
        where waits
    {
        if result.count == 0 or width == 0 or height == 0 or depth == 0
        {
            return
        }

        let device   = try .openedDevice()
        let features = device.features()
        let groups   = try checkComputeDispatch(features, shader, #sizeof(P), [width, height, depth])
        let size     = try computeStorageSize(features, source.count, #sizeof(S))
        discard try computeStorageSize(features, result.count, #sizeof(T))
        let pipeline = try .pipelineOf(shader)

        let buffer = try device.createBuffer({size: size, usage: .Storage}, Slice.asBytes(source))
        defer device.destroyBuffer(buffer)
        .counters.uploadBytes += size
        let entry = try device.createBufferDescriptor(buffer, 0, size)
        defer device.destroyDescriptor(entry)
        let input = try Canvas.ConstElements!{S}.fromDescriptor(entry)
        let bindOutput = func|ref bind, input|(output: Canvas.Elements!{T})->P => bind(input, output)
        try .dispatchOutput(device, pipeline, Slice.asMutableBytes(result), bindOutput, groups, preserve: false)
    }
}

private impl ComputeContext
{
    mtd dispatchOutput!{T, P}(device: IDevice, pipeline: PipelineHandle, bytes: [..] u8,
                              bind: func||(Canvas.Elements!{T})->P, groups: [3] u32, preserve: bool) fail
        where waits
    {
        let size = bytes.count
        let buffer = try device.createBuffer({size: size, usage: .Storage | .CopySource}, preserve ? bytes : [])
        if preserve
        {
            .counters.uploadBytes += size
        }

        defer device.destroyBuffer(buffer)
        let entry = try device.createBufferDescriptor(buffer, 0, size)
        defer device.destroyDescriptor(entry)
        let readback = try device.createBuffer({size: size, usage: .CopyDest, memory: .Readback}, [])
        defer device.destroyBuffer(readback)

        var commands: CommandList
        commands.barrier(Barrier.ofBuffer(buffer, .AnyRead, .ShaderWrite))
        recordComputeDispatch(ref commands, pipeline, bind({entry.index}), groups)
        .counters.recordedDispatches += 1
        commands.barrier(Barrier.ofBuffer(buffer, .ShaderWrite, .CopySource))
        commands.copyBuffer(buffer, 0, readback, 0, size)
        let ticket = try device.submit({lists: [ref commands]})
        .counters.submissions += 1
        .counters.waits += 1
        try device.wait(ticket)
        try device.invalidateBuffer(readback, 0, size)
        let returned = try device.mapBuffer(readback)
        Slice.copy(bytes, returned[until size])
        .counters.readbackBytes += size
    }

    mtd const openedDevice()->IDevice fail
        where result from me
    {
        if let device = .device
        {
            return device
        }

        fail Errors.BadParameterError{"The compute context must be open before dispatch"}
    }

    mtd pipelineOf(shader: *const Swag.ShaderCode)->PipelineHandle fail
        where .pipelines keeps shader
    {
        let device = try .openedDevice()
        for entry in .pipelines where entry.shader.constantSize == shader.constantSize and entry.shader.name == shader.name
        {
            if Slice.equals(entry.shader.words, shader.words)
            {
                .counters.pipelineReuses += 1
                return entry.pipeline
            }
        }

        let pipeline = try device.createComputePipeline({shaders: {compute: shader}})
        .pipelines.add({shader, pipeline})
        .counters.pipelinesCreated += 1
        return pipeline
    }
}

private func computeOutputWidth(count: u64)->u32 fail
{
    if count > Swag.U32.Max
    {
        fail Errors.BadParameterError{"The compute output exceeds a 32-bit invocation extent"}
    }

    return cast(u32, count)
}

// Checks the dynamic path before a dispatch changes its list.
internal func checkComputeDispatch(features: DeviceFeatures, shader: *const Swag.ShaderCode, pushSize: u64,
                                   extent: [3] u32)->[3] u32 fail
{
    if shader.stage != .Compute or shader.words.count == 0
    {
        fail Errors.BadParameterError{"Dispatch requires compiled compute shader code"}
    }

    if shader.workgroup[0] == 0 or shader.workgroup[1] == 0 or shader.workgroup[2] == 0
    {
        fail Errors.BadParameterError{"A compute workgroup must have nonzero dimensions"}
    }

    if shader.constantSize != pushSize
    {
        fail Errors.BadParameterError{"The push constant size differs from the compute shader declaration"}
    }

    if pushSize > features.maxPushConstantBytes
    {
        fail Errors.BadParameterError{"The compute push constants exceed the device limit"}
    }

    let groups = computeGroups(extent, shader.workgroup)
    try checkDispatchGroupCounts(groups, features.maxDispatchGroups)
    for count, axis in groups where cast(u64, count) * shader.workgroup[axis] > cast(u64, Swag.U32.Max) + 1
    {
        fail Errors.BadParameterError{"The rounded compute grid overflows its invocation indices"}
    }

    return groups
}

// Records the validated pipeline, block and grid after the caller has ordered its resources.
internal func recordComputeDispatch!{T}(commands: *CommandList, pipeline: PipelineHandle, push: T, groups: [3] u32)
    where ends commands.commands
{
    commands.setPipeline(pipeline)
    #static if #sizeof(T)
    {
        commands.setPushConstants(push)
    }

    commands.dispatch(groups[0], groups[1], groups[2])
}
