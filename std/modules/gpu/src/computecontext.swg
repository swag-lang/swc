#global public

using Core

private struct ComputePipelineEntry
{
    shader:   *const Swag.ShaderCode
    pipeline: PipelineHandle
}

private struct ComputeInputBinding
{
    buffer:     BufferHandle
    descriptor: Descriptor
}

private impl ComputeInputBinding
{
    mtd const release(device: IDevice)
    {
        device.destroyDescriptor(.descriptor)
        device.destroyBuffer(.buffer)
    }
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

// Last phase reached by a traced compute dispatch.
enum ComputeDispatchStage
{
    None          // The context has yet to dispatch.
    Preflight     // The context or dispatch parameters are invalid.
    Pipeline      // Creating or finding the pipeline failed.
    Allocation    // A temporary resource or descriptor could not be allocated.
    Submission    // Submission of a recorded list was attempted.
    Wait          // The submitted list did not complete successfully.
    Readback      // Completion succeeded but preparing host readback failed.
    Empty         // The dispatch had no work.
    Recorded      // The list is ready for the caller to submit.
    Complete      // The requested work and any host observation succeeded.
}

// One optional record of a compute call on a borrowed device.
struct ComputeDispatchTrace
{
    public readonly
    {
        stage:        ComputeDispatchStage
        shader:       String
        sourceFile:   String            // Shader declaration, or the generated loop's source file.
        sourceLine:   u32               // One-based; zero when the code has no source record.
        sourceColumn: u32
        device:       String
        extent:       [3] u32           // Requested logical grid.
        groups:       [3] u32           // Validated dispatch workgroups.
        stats:        ComputeContextStats // Work done by this call, including on failure.
        barriers:     u64               // Recorded resource transitions.
        copies:       u64               // Recorded buffer-copy commands.
        parameterBytes: u64             // Bytes uploaded for an oversized named parameter record.
        elapsedNs:    u64               // Host time through cleanup, including any wait.
        commands:     ComputeCommandTrace
    }
}

private struct ComputeTraceStart
{
    counters: ComputeContextStats
    ticks:    u64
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
    trace:     maybe *ComputeDispatchTrace
    measureGpu: bool
}

impl ComputeContext
{
    // Returns a snapshot of the context's counters since it opened.
    //
    // Transfer counts describe host data handed to or returned by the helpers. Whether the driver
    // stages them or uses shared memory depends on the device. Raw caller submissions are separate.
    mtd const stats()->ComputeContextStats => .counters

    // Borrows a device until [[Gpu.ComputeContext.close]].
    //
    // An optional trace must live through close. Each dispatch replaces it after shader binding.
    // The trace owns its strings and remains available after close. Set measureGpu with a trace
    // to time the synchronous helpers' submissions. Recording into a caller's list adds no queries.
    mtd open(device: IDevice, trace: maybe *ComputeDispatchTrace = null, measureGpu = false) fail
        where .device keeps device
        where .trace keeps trace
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
        .trace  = trace
        .measureGpu = measureGpu
        if let result = trace
        {
            deref result = {}
        }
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
        try .dispatchCode(commands, Swag.Shader.of!{T, .Compute}(entry), push, width, height, depth)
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
        let start = .trace ? .beginTrace(shader, [width, height, depth]) : ComputeTraceStart{}
        defer if let trace = .trace { .finishTrace(trace, start) }
        if width == 0 or height == 0 or depth == 0
        {
            .traceStage(.Empty)
            return
        }

        let device = try .openedDevice()
        let groups = try checkComputeDispatch(device.features(), shader, #sizeof(T), [width, height, depth])
        .tracePipeline(groups)
        let pipeline = try .pipelineOf(shader)
        let first = commands.commands.count
        recordComputeDispatch(commands, pipeline, push, groups)
        .counters.recordedDispatches += 1
        if let trace = .trace
        {
            trace.commands.addKernel(shader, trace.extent, groups, commands.commands.count - 1)
            trace.commands.capture(commands, first)
        }
        .traceStage(.Recorded)
    }

    // Runs a named compute function over the elements of its only buffer.
    //
    // The buffer determines the 1D extent. The shader must skip trailing workgroup invocations.
    // Oversized parameter records may use compiler-generated read-only storage when the device
    // cannot fit the record in push constants.
    #[Swag.Macro]
    mtd dispatchToBuffer!{T, P}(entry: #code, values: [..] T,
                                bind: func||(Canvas.Elements!{T})->P) fail
    {
        try .dispatchToBuffer(entry, values, bind, try computeOutputWidth(values.count))
    }

    // Runs a named compute function with the buffer binding produced by `bind`.
    //
    // See [[Gpu.ComputeContext.dispatchBuffer]] for the transfer and completion contract.
    #[Swag.Macro]
    mtd dispatchToBuffer!{T, P}(entry: #code, values: [..] T,
                                bind: func||(Canvas.Elements!{T})->P,
                                width: u32, height: u32 = 1, depth: u32 = 1) fail
    {
        try .runBufferBytes(Swag.Shader.of!{P, .Compute}(entry), Slice.asMutableBytes(values), bind,
                            width, height, depth, preserve: true, allowParameterBuffer: true)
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
        try .runBufferBytes(shader, bytes, bind, width, height, depth, preserve: true)
    }

    // Binds packed bytes as a typed output and waits for readback. The original host bytes
    // are not uploaded. Device output starts at zero. The byte count must contain complete
    // elements. Failure leaves the original bytes intact.
    mtd dispatchWriteBytes!{T, P}(shader: *const Swag.Shader.Code, bytes: [..] u8,
                                  bind: func||(Canvas.Elements!{T})->P,
                                  width: u32, height: u32 = 1, depth: u32 = 1) fail
        where .pipelines keeps shader
        where waits
    {
        try .runBufferBytes(shader, bytes, bind, width, height, depth, preserve: false)
    }

    // Runs a named compute function once per element of its output slice.
    //
    // The compiler verifies the binding's push constant type. The shader must skip any
    // trailing workgroup invocations. Oversized parameters may use the compiler's storage variant.
    // See [[Gpu.ComputeContext.dispatchTransform]] for the
    // source snapshot, resource ownership and readback contract.
    #[Swag.Macro]
    mtd transformBuffer!{S, T, P}(entry: #code, source: [..] const S, result: [..] T,
                                 bind: func||(Canvas.ConstElements!{S}, Canvas.Elements!{T})->P) fail
    {
        try .runTransform(Swag.Shader.of!{P, .Compute}(entry), source, result, bind, try computeOutputWidth(result.count),
                          1, 1, allowParameterBuffer: true)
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
        try .runTransform(shader, source, result, bind, width, height, depth)
    }

    // Binds packed input and output bytes as separate typed buffers on the device.
    //
    // Each byte count must contain complete elements of its bound type. No host alignment is
    // required. The source is copied before execution and the result is updated after readback.
    mtd dispatchTransformBytes!{S, T, P}(shader: *const Swag.Shader.Code, source: [..] const u8, result: [..] u8,
                                        bind: func||(Canvas.ConstElements!{S}, Canvas.Elements!{T})->P,
                                        width: u32, height: u32 = 1, depth: u32 = 1) fail
        where .pipelines keeps shader
        where waits
    {
        try .runTransform(shader, source, result, bind, width, height, depth)
    }

    // Runs a named compute function over the elements of its only output slice.
    //
    // The device sees separate read-only snapshots, including when the input slices overlap.
    // The shader must skip any trailing workgroup invocations.
    #[Swag.Macro]
    mtd transformBuffer!{L, R, T, P}(entry: #code, left: [..] const L, right: [..] const R, result: [..] T,
                                    bind: func||(Canvas.ConstElements!{L}, Canvas.ConstElements!{R}, Canvas.Elements!{T})->P) fail
    {
        try .runBinaryTransform(Swag.Shader.of!{P, .Compute}(entry), left, right, result, bind, try computeOutputWidth(result.count),
                                1, 1, allowParameterBuffer: true)
    }

    // Runs a compute shader with two read-only inputs and a zeroed output buffer.
    //
    // Readback updates the output only on success. Use a named [[Gpu.ComputeContext.transformBuffer]]
    // when the compiler can check the push constant type and infer the extent.
    mtd dispatchTransform!{L, R, T, P}(shader: *const Swag.Shader.Code, left: [..] const L, right: [..] const R,
                                      result: [..] T, bind: func||(Canvas.ConstElements!{L}, Canvas.ConstElements!{R}, Canvas.Elements!{T})->P,
                                      width: u32, height: u32 = 1, depth: u32 = 1) fail
        where .pipelines keeps shader
        where waits
    {
        try .runBinaryTransform(shader, left, right, result, bind, width, height, depth)
    }
}

private impl ComputeContext
{
    mtd runBinaryTransform!{L, R, T, P}(shader: *const Swag.Shader.Code, left: [..] const L, right: [..] const R,
                                       result: [..] T, bind: func||(Canvas.ConstElements!{L}, Canvas.ConstElements!{R}, Canvas.Elements!{T})->P,
                                       width, height, depth: u32, allowParameterBuffer = false) fail
        where .pipelines keeps shader
        where waits
    {
        let start = .trace ? .beginTrace(shader, [width, height, depth]) : ComputeTraceStart{}
        defer if let trace = .trace { .finishTrace(trace, start) }
        if result.count == 0 or width == 0 or height == 0 or depth == 0
        {
            .traceStage(.Empty)
            return
        }

        let device   = try .openedDevice()
        let features = device.features()
        let code     = try selectComputeCode(features, shader, #sizeof(P), allowParameterBuffer)
        let groups   = try checkComputeDispatch(features, code, code == shader ? #sizeof(P) : #sizeof(u32),
                                               [width, height, depth])
        discard try computeStorageSize(features, left.count, #sizeof(L))
        discard try computeStorageSize(features, right.count, #sizeof(R))
        discard try computeStorageSize(features, result.count, #sizeof(T))
        .tracePipeline(groups)
        let pipeline = try .pipelineOf(code)
        .traceStage(.Allocation)

        let leftInput = try .prepareInput(device, Slice.asBytes(left))
        defer leftInput.release(device)
        let rightInput = try .prepareInput(device, Slice.asBytes(right))
        defer rightInput.release(device)
        let lhs = try Canvas.ConstElements!{L}.fromDescriptor(leftInput.descriptor)
        let rhs = try Canvas.ConstElements!{R}.fromDescriptor(rightInput.descriptor)
        let bindOutput = func|ref bind, lhs, rhs|(output: Canvas.Elements!{T})->P => bind(lhs, rhs, output)
        try .dispatchOutput(device, code, pipeline, Slice.asMutableBytes(result), bindOutput, groups, preserve: false,
                            useParameterBuffer: code != shader)
    }
    mtd prepareInput(device: IDevice, bytes: [..] const u8)->ComputeInputBinding fail
    {
        let buffer = try device.createBuffer({size: bytes.count, usage: .Storage}, bytes)
        defer #fail device.destroyBuffer(buffer)
        .counters.uploadBytes += bytes.count
        let descriptor = try device.createBufferDescriptor(buffer, 0, bytes.count)
        return {buffer, descriptor}
    }

    mtd prepareParameters!{P}(device: IDevice, parameters: *const P)->ComputeInputBinding fail
    {
        let words = computeParameterWords(parameters)
        let bytes = Slice.asBytes(words.toSlice())
        let binding = try .prepareInput(device, bytes)
        if let trace = .trace
        {
            trace.parameterBytes = bytes.count
        }

        return binding
    }

    mtd runBufferBytes!{T, P}(shader: *const Swag.Shader.Code, bytes: [..] u8,
                              bind: func||(Canvas.Elements!{T})->P,
                              width, height, depth: u32, preserve: bool, allowParameterBuffer = false) fail
        where .pipelines keeps shader
        where waits
    {
        let start = .trace ? .beginTrace(shader, [width, height, depth]) : ComputeTraceStart{}
        defer if let trace = .trace { .finishTrace(trace, start) }
        #assert(#sizeof(T) > 0)
        if bytes.count % #sizeof(T) != 0
        {
            fail Errors.BadParameterError{"The byte count is not a whole number of compute buffer elements"}
        }

        if bytes.count == 0 or width == 0 or height == 0 or depth == 0
        {
            .traceStage(.Empty)
            return
        }

        let device   = try .openedDevice()
        let features = device.features()
        let code     = try selectComputeCode(features, shader, #sizeof(P), allowParameterBuffer)
        let groups   = try checkComputeDispatch(features, code, code == shader ? #sizeof(P) : #sizeof(u32),
                                               [width, height, depth])
        discard try computeStorageSize(features, bytes.count, 1)
        .tracePipeline(groups)
        let pipeline = try .pipelineOf(code)
        .traceStage(.Allocation)

        try .dispatchOutput(device, code, pipeline, bytes, bind, groups, preserve, useParameterBuffer: code != shader)
    }

    mtd runTransform!{S, T, P, Source, Output}(shader: *const Swag.Shader.Code, source: [..] const Source, result: [..] Output,
                                              bind: func||(Canvas.ConstElements!{S}, Canvas.Elements!{T})->P,
                                              width, height, depth: u32, allowParameterBuffer = false) fail
        where .pipelines keeps shader
        where waits
    {
        let start = .trace ? .beginTrace(shader, [width, height, depth]) : ComputeTraceStart{}
        defer if let trace = .trace { .finishTrace(trace, start) }
        #static if Source != S
        {
            #assert(Source == u8 and #sizeof(S) > 0)
            if source.count % #sizeof(S) != 0
            {
                fail Errors.BadParameterError{"The input byte count is not a whole number of compute buffer elements"}
            }
        }
        #static if Output != T
        {
            #assert(Output == u8 and #sizeof(T) > 0)
            if result.count % #sizeof(T) != 0
            {
                fail Errors.BadParameterError{"The output byte count is not a whole number of compute buffer elements"}
            }
        }

        if result.count == 0 or width == 0 or height == 0 or depth == 0
        {
            .traceStage(.Empty)
            return
        }

        let device   = try .openedDevice()
        let features = device.features()
        let code     = try selectComputeCode(features, shader, #sizeof(P), allowParameterBuffer)
        let groups   = try checkComputeDispatch(features, code, code == shader ? #sizeof(P) : #sizeof(u32),
                                               [width, height, depth])
        discard try computeStorageSize(features, source.count, #sizeof(Source))
        discard try computeStorageSize(features, result.count, #sizeof(Output))
        .tracePipeline(groups)
        let pipeline = try .pipelineOf(code)
        .traceStage(.Allocation)

        let sourceInput = try .prepareInput(device, Slice.asBytes(source))
        defer sourceInput.release(device)
        let input = try Canvas.ConstElements!{S}.fromDescriptor(sourceInput.descriptor)
        let bindOutput = func|ref bind, input|(output: Canvas.Elements!{T})->P => bind(input, output)
        try .dispatchOutput(device, code, pipeline, Slice.asMutableBytes(result), bindOutput, groups, preserve: false,
                            useParameterBuffer: code != shader)
    }

    mtd dispatchOutput!{T, P}(device: IDevice, shader: *const Swag.Shader.Code, pipeline: PipelineHandle, bytes: [..] u8,
                              bind: func||(Canvas.Elements!{T})->P, groups: [3] u32, preserve, useParameterBuffer: bool) fail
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
        let parameters = bind({entry.index})
        var parameterBuffer: ComputeInputBinding
        defer if parameterBuffer.descriptor.isValid() { parameterBuffer.release(device) }
        if useParameterBuffer
        {
            parameterBuffer = try .prepareParameters(device, ref parameters)
            recordComputeDispatch(ref commands, pipeline, parameterBuffer.descriptor.index, groups)
        }
        else
        {
            recordComputeDispatch(ref commands, pipeline, parameters, groups)
        }
        .counters.recordedDispatches += 1
        if let trace = .trace
        {
            trace.commands.addKernel(shader, trace.extent, groups, commands.commands.count - 1, useParameterBuffer)
        }
        commands.barrier(Barrier.ofBuffer(buffer, .ShaderWrite, .CopySource))
        commands.copyBuffer(buffer, 0, readback, 0, size)
        var timer: ComputeTimestampSample
        defer timer.release(device)
        var ticket: SubmitTicket
        if let trace = .trace
        {
            trace.stage = .Submission
            trace.commands.capture(ref commands)
            trace.barriers = trace.commands.barriers
            trace.copies   = trace.commands.copies
            ticket = try timer.submit(device, ref commands, ref trace.commands)
        }
        else
        {
            ticket = try device.submit({lists: [ref commands]})
        }
        .counters.submissions += 1
        .counters.waits += 1
        .traceStage(.Wait)
        try device.wait(ticket)
        if let trace = .trace
        {
            timer.read(device, ref trace.commands)
        }
        .traceStage(.Readback)
        try device.invalidateBuffer(readback, 0, size)
        let returned = try device.mapBuffer(readback)
        Slice.copy(bytes, returned[until size])
        .counters.readbackBytes += size
        .traceStage(.Complete)
    }

    mtd beginTrace(shader: *const Swag.Shader.Code, extent: [3] u32)->ComputeTraceStart
    {
        let start = ComputeTraceStart{.counters, Time.monotonicTicks()}
        let trace = unwrap .trace
        deref trace = {stage: .Preflight, shader: shader.name, sourceFile: shader.sourceFile,
                       sourceLine: shader.sourceLine, sourceColumn: shader.sourceColumn, extent: extent}
        if let device = .device
        {
            let features = device.features()
            trace.device = features.name
            trace.commands.setup(features, .measureGpu)
        }
        return start
    }

    mtd const finishTrace(trace: *ComputeDispatchTrace, start: ComputeTraceStart)
    {
        trace.elapsedNs = monotonicTicksToNanoseconds(Time.monotonicTicks() - start.ticks)
        trace.stats = {recordedDispatches: .counters.recordedDispatches - start.counters.recordedDispatches,
                       pipelinesCreated:   .counters.pipelinesCreated - start.counters.pipelinesCreated,
                       pipelineReuses:     .counters.pipelineReuses - start.counters.pipelineReuses,
                       uploadBytes:        .counters.uploadBytes - start.counters.uploadBytes,
                       readbackBytes:      .counters.readbackBytes - start.counters.readbackBytes,
                       submissions:        .counters.submissions - start.counters.submissions,
                       waits:              .counters.waits - start.counters.waits}
        trace.commands.advance(trace.stage, trace.stats.submissions, trace.stats.waits)
    }

    #[Swag.Inline]
    mtd traceStage(stage: ComputeDispatchStage)
    {
        if let trace = .trace
        {
            trace.stage = stage
        }
    }

    #[Swag.Inline]
    mtd tracePipeline(groups: [3] u32)
    {
        if let trace = .trace
        {
            trace.stage  = .Pipeline
            trace.groups = groups
        }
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
        let cached = .cachedPipeline(shader)
        if cached.isValid()
        {
            .counters.pipelineReuses += 1
            return cached
        }

        let pipeline = try device.createComputePipeline({shaders: {compute: shader}})
        .pipelines.add({shader, pipeline})
        .counters.pipelinesCreated += 1
        return pipeline
    }
}

internal impl ComputeContext
{
    // Tests whether the exact shader already has a pipeline without creating a device or command.
    mtd const cachedPipeline(shader: *const Swag.ShaderCode)->PipelineHandle
    {
        for entry in .pipelines where entry.shader.constantSize == shader.constantSize and entry.shader.name == shader.name
        {
            if Slice.equals(entry.shader.words, shader.words)
            {
                return entry.pipeline
            }
        }
        return {}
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

// Snapshots a typed parameter block as the words read by the storage-backed shader.
#[Swag.Trusted("The byte view stays inside the parameter record and is copied before upload.")]
internal func computeParameterWords!{P}(parameters: *const P)->Array!{u32}
{
    var words: Array!{u32}
    words.resize((#sizeof(P) + 3) / 4)
    let bytes = Slice.asMutableBytes(words.toSlice())
    Slice.copy(bytes[until #sizeof(P)], Swag.makeSlice(cast([*] const u8, parameters), #sizeof(P)))
    return #move words
}

// Named helpers can use the compiler's equivalent storage-backed code on smaller devices.
internal func selectComputeCode(features: DeviceFeatures, shader: *const Swag.ShaderCode, pushSize: u64,
                               allowParameterBuffer: bool)->*const Swag.ShaderCode fail
    where result from shader
{
    if allowParameterBuffer and pushSize > features.maxPushConstantBytes and
       shader.stage == .Compute and shader.constantSize == pushSize
    {
        if let variant = shader.parameterVariant
        {
            discard try computeStorageSize(features, (pushSize + 3) / 4, #sizeof(u32))
            return variant
        }
    }

    return shader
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
