#global private
#global #[Swag.StrictSafety]

using Core

#[Swag.Shader.Compute(4)]
private func tracedMap(args: ResidentTransform!{u32, u32})
{
    let index = Swag.Shader.globalInvocationId().x
    if index < args.outputCount
    {
        args.output[index] = args.input[index] + 10
    }
}

private struct TraceMapPush
{
    source: Canvas.ConstElements!{u32}
    target: Canvas.Elements!{u32}
    count:  u32
}

#[Swag.Shader.Compute(4)]
private func tracedSyncMap(args: TraceMapPush)
{
    let index = Swag.Shader.globalInvocationId().x
    if index < args.count
    {
        args.target[index] = args.source[index] + 10
    }
}

#[Swag.Shader.Compute(4)]
private func tracedOutOfBounds(args: ResidentTransform!{u32, u32})
{
    let index = Swag.Shader.globalInvocationId().x
    args.output[args.outputCount + index] = index
}

private func assertTraceKernel(kernel: *const ComputeKernelTrace, code: *const Swag.ShaderCode)
{
    Swag.require(kernel.shader == code.name and kernel.sourceFile == code.sourceFile)
    Swag.require(kernel.sourceLine == code.sourceLine and kernel.sourceColumn == code.sourceColumn and kernel.sourceLine != 0)
    Swag.require(String.endsWith(kernel.sourceFile, "computetrace.swg"))
    Swag.require(Slice.equals(kernel.workgroup, code.workgroup) and kernel.hasResourceInfo == code.hasResourceInfo)
}

internal func verifyCommandTraceDevice(device: IDevice) fail
{
    var trace: ComputeCommandTrace
    var batch: ResidentCompute
    try batch.open(device, trace: ref trace)
    defer expect batch.close()

    let data: [5] u32 = [1, 2, 3, 4, 5]
    let source = try batch.upload(data)
    let intermediate = try batch.createBuffer!{u32}(data.count)
    let target = try batch.createBuffer!{u32}(data.count)
    let sourceId = batch.buffers[0].handle.id
    let intermediateId = batch.buffers[1].handle.id
    let targetHandle = batch.buffers[2].handle
    let targetId = targetHandle.id
    try batch.transform(tracedMap, source, intermediate)
    try batch.transform(tracedMap, source, target)
    try batch.transform(tracedMap, intermediate, target)
    Swag.require(trace.stage == .Recorded and trace.kernels.count == 3 and trace.submissions == 0)

    var result: [5] u32 = [99, 99, 99, 99, 99]
    try batch.observeBuffer(targetHandle, #sizeof(u32), Slice.asMutableBytes(result[1 until 4]))
    Swag.require(Slice.equals(result, [99_u32, 22, 23, 24, 99]))
    Swag.require(trace.stage == .Complete and trace.dispatches == 3 and trace.barriers == 6 and trace.copies == 1)
    Swag.require(trace.submissions == 1 and trace.waits == 1 and trace.omittedKernels == 0 and trace.omittedBarriers == 0)
    Swag.require(trace.device == device.features().name and trace.deviceIdentity == device.features().identity)
    let caps = device.features()
    Swag.require(trace.capabilities.maxStorageBufferBytes == caps.maxStorageBufferBytes)
    Swag.require(trace.capabilities.maxPushConstantBytes == caps.maxPushConstantBytes)
    Swag.require(trace.capabilities.timestamps == caps.timestamps and trace.capabilities.calibratedTimestamps == caps.calibratedTimestamps)
    Swag.require(trace.capabilities.float32Rte == caps.float32Rte and trace.capabilities.float32DenormPreserve == caps.float32DenormPreserve)
    for kernel in trace.kernels
    {
        assertTraceKernel(kernel, Swag.Shader.of(tracedMap))
        Swag.require(Slice.equals(kernel.extent, [5_u32, 1, 1]) and Slice.equals(kernel.groups, [2_u32, 1, 1]))
        Swag.require(not kernel.parameterBuffer)
    }

    var slot: s32
    for op in trace.transitions
    {
        Swag.require(op.change.resource == .Buffer and op.change.resourceId() != sourceId)
        if slot != 0
        {
            Swag.require(trace.transitions[slot - 1].commandIndex <= op.commandIndex)
        }
        slot += 1
    }
    Swag.require(trace.transitions[0].change.buffer.id == intermediateId and trace.transitions[0].change.after == .ShaderWrite)
    Swag.require(trace.transitions[1].change.buffer.id == targetId and trace.transitions[1].change.after == .ShaderWrite)
    Swag.require(trace.transitions[2].change.buffer.id == intermediateId and trace.transitions[2].change.before == .ShaderWrite)
    Swag.require(trace.transitions[2].change.after == .AnyRead)
    Swag.require(trace.transitions[3].change.buffer.id == targetId and trace.transitions[3].change.before == .ShaderWrite)
    Swag.require(trace.transitions[3].change.after == .ShaderWrite)
    Swag.require(trace.transitions[4].change.before == .ShaderWrite and trace.transitions[4].change.after == .CopySource)
    Swag.require(trace.transitions[5].change.before == .CopySource and trace.transitions[5].change.after == .AnyRead)
    Swag.require(trace.bufferCopies.count == 1 and trace.omittedCopies == 0)
    let observed = trace.bufferCopies[0]
    Swag.require(observed.source == targetHandle and observed.sourceOffset == #sizeof(u32) and observed.bytes == 3 * #sizeof(u32))
    Swag.require(observed.destination.isValid() and observed.destination != targetHandle and observed.destinationOffset == 0)
    Swag.require(trace.transitions[4].change.buffer == observed.source and trace.transitions[5].change.buffer == observed.source)
    Swag.require(trace.transitions[4].commandIndex + 1 == observed.commandIndex and observed.commandIndex + 1 == trace.transitions[5].commandIndex)
    let writtenSnapshot = trace

    // Observing a resting buffer records no shader or artificial write dependency.
    try batch.observe(target, result)
    Swag.require(Slice.equals(result, [21_u32, 22, 23, 24, 25]))
    Swag.require(trace.dispatches == 0 and trace.barriers == 2 and trace.copies == 1 and trace.submissions == 1 and trace.waits == 1)
    Swag.require(trace.transitions[0].change.before == .AnyRead and trace.transitions[0].change.after == .CopySource)
    Swag.require(trace.bufferCopies[0].sourceOffset == 0 and trace.bufferCopies[0].bytes == #sizeof(#type [5] u32))

    // Reject a submitted list whose final copy goes outside the source. Keep its recorded
    // ranges for diagnosis, and release the pending list so a new recording can reuse the storage.
    try batch.transform(tracedMap, source, target)
    requireError(try batch.observeBuffer(targetHandle, #sizeof(#type [5] u32), Slice.asMutableBytes(result[until 1])), Errors.BadParameterError)
    Swag.require(Slice.equals(result, [21_u32, 22, 23, 24, 25]))
    Swag.require(trace.stage == .Submission and trace.submissions == 0 and trace.waits == 0)
    Swag.require(trace.bufferCopies.count == 1 and trace.bufferCopies[0].source == targetHandle)
    Swag.require(trace.bufferCopies[0].sourceOffset == #sizeof(#type [5] u32) and trace.bufferCopies[0].bytes == #sizeof(u32))
    Swag.require(not batch.ticket.isValid() and batch.commands.isEmpty())

    try batch.transform(tracedMap, source, target)
    batch.clear()
    Swag.require(trace.stage == .None and trace.kernels.isEmpty() and trace.transitions.isEmpty() and trace.bufferCopies.isEmpty())
    try batch.transform(tracedMap, source, target)
    let ticket = try batch.submit()
    Swag.require(ticket.isValid() and trace.stage == .Submission and trace.submissions == 1 and trace.waits == 0)
    Swag.require(trace.dispatches == 1 and trace.kernels.count == 1 and trace.transitions.count == 2 and trace.copies == 0)
    batch.clear()
    Swag.require(trace.stage == .Submission and trace.kernels.count == 1)
    try batch.close()
    Swag.require(device.isComplete(ticket) and trace.stage == .Complete and trace.waits == 1)
    assertTraceKernel(ref trace.kernels[0], Swag.Shader.of(tracedMap))
    Swag.require(trace.bufferCopies.isEmpty() and writtenSnapshot.bufferCopies.count == 1)
    Swag.require(writtenSnapshot.bufferCopies[0].source == targetHandle and writtenSnapshot.bufferCopies[0].sourceOffset == #sizeof(u32))
}

#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    expect verifyCommandTraceDevice(device)
}

#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    var trace: ComputeDispatchTrace
    var context: ComputeContext
    expect context.open(gpu, ref trace)
    defer context.close()

    let input = [3_u32, 7]
    var output: [2] u32
    let bind = func||(source: Canvas.ConstElements!{u32}, target: Canvas.Elements!{u32})->TraceMapPush
    {
        return {source, target, 2}
    }
    expect context.transformBuffer(tracedSyncMap, input, output, bind)
    Swag.require(Slice.equals(output, [13_u32, 17]))
    Swag.require(trace.stage == .Complete and trace.commands.stage == .Complete)
    Swag.require(trace.barriers == 2 and trace.commands.barriers == 2 and trace.copies == 1 and trace.commands.copies == 1)
    Swag.require(trace.commands.dispatches == 1 and trace.commands.submissions == 1 and trace.commands.waits == 1)
    Swag.require(trace.commands.transitions.count == 2 and trace.commands.omittedBarriers == 0)
    Swag.require(trace.commands.transitions[0].change.before == .AnyRead and trace.commands.transitions[0].change.after == .ShaderWrite)
    Swag.require(trace.commands.transitions[1].change.before == .ShaderWrite and trace.commands.transitions[1].change.after == .CopySource)
    Swag.require(trace.commands.transitions[0].change.buffer == trace.commands.transitions[1].change.buffer)
    Swag.require(trace.commands.bufferCopies.count == 1 and trace.commands.omittedCopies == 0)
    let copy = trace.commands.bufferCopies[0]
    Swag.require(copy.source == trace.commands.transitions[1].change.buffer and copy.destination.isValid())
    Swag.require(copy.sourceOffset == 0 and copy.destinationOffset == 0 and copy.bytes == #sizeof(#type [2] u32))
    Swag.require(copy.commandIndex == trace.commands.transitions[1].commandIndex + 1)
    assertTraceKernel(ref trace.commands.kernels[0], Swag.Shader.of(tracedSyncMap))

    var list: CommandList
    list.barrier(Barrier.ofBuffer(BufferHandle{41}, .AnyRead, .ShaderWrite))
    list.copyBuffer(BufferHandle{41}, 0, BufferHandle{42}, 0, 4)
    let arguments = TraceMapPush{}
    expect context.dispatch(ref list, tracedSyncMap, arguments, 2)
    Swag.require(trace.commands.stage == .Recorded and trace.commands.transitions.isEmpty() and trace.commands.bufferCopies.isEmpty())
    Swag.require(trace.commands.dispatches == 1 and trace.commands.submissions == 0 and trace.commands.copies == 0)
    Swag.require(trace.commands.kernels[0].commandIndex == list.commands.count - 1)
    expect context.dispatch(ref list, tracedSyncMap, arguments, 0)
    Swag.require(trace.commands.stage == .Empty and trace.commands.dispatches == 0 and trace.commands.kernels.isEmpty())

    var extra = largeParameterValues()
    let large = func|ref extra|(target: Canvas.Elements!{u32})->LargeInPlace => {target, extra, 2}
    expect context.dispatchToBuffer(addLargeParameters, output, large)
    let physical = unwrap Swag.Shader.of(addLargeParameters).parameterVariant
    Swag.require(trace.commands.stage == .Complete and trace.parameterBytes == #sizeof(LargeInPlace))
    Swag.require(trace.commands.kernels[0].parameterBuffer and trace.commands.kernels[0].shader == physical.name)
    Swag.require(trace.commands.kernels[0].sourceFile == physical.sourceFile and trace.commands.kernels[0].sourceLine == physical.sourceLine)
}

#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    var trace: ComputeCommandTrace
    var batch: ResidentCompute
    expect batch.open(device, maxPasses: 270, trace: ref trace)
    defer expect batch.close()
    let source = expect batch.upload([1_u32])
    let output = expect batch.createBuffer!{u32}(1)
    for _ in 270
    {
        expect batch.transform(tracedMap, source, output)
    }
    discard expect batch.submit()
    Swag.require(trace.stage == .Submission and trace.dispatches == 270 and trace.barriers == 271 and trace.copies == 0)
    Swag.require(trace.kernels.count == 128 and trace.omittedKernels == 142)
    Swag.require(trace.transitions.count == 256 and trace.omittedBarriers == 15)
    Swag.require(trace.transitions[255].change.before == .ShaderWrite and trace.transitions[255].change.after == .ShaderWrite)
    expect batch.wait()
    Swag.require(trace.stage == .Complete and trace.omittedBarriers == 15)
}

#test
{
    // Count all commands, even when capturing only a suffix and retaining a bounded prefix.
    var list: CommandList
    let source = BufferHandle{41}
    let target = BufferHandle{42}
    list.copyBuffer(source, 0, target, 4, 4)
    for i in 133_u64
    {
        list.copyBuffer(source, i * 4, target, (i + 1) * 4, 4)
    }
    var trace: ComputeCommandTrace
    trace.capture(ref list, 1)
    Swag.require(trace.copies == 133 and trace.bufferCopies.count == 128 and trace.omittedCopies == 5)
    let first = trace.bufferCopies[0]
    let last = trace.bufferCopies[127]
    Swag.require(first.commandIndex == 1 and first.source == source and first.destination == target)
    Swag.require(last.commandIndex == 128 and last.sourceOffset == 127 * 4 and last.destinationOffset == 128 * 4 and last.bytes == 4)
    list.clear()
    trace.capture(ref list)
    Swag.require(trace.copies == 0 and trace.bufferCopies.isEmpty() and trace.omittedCopies == 0)
}

#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    let baseline = gpu.memoryStatus().heaps[0].usage
    var trace: ComputeCommandTrace
    var batch: ResidentCompute
    expect batch.open(gpu, trace: ref trace)
    defer expect batch.close()
    let source = expect batch.upload([1_u32])
    let output = expect batch.createBuffer!{u32}(1)
    let outputHandle = batch.buffers[1].handle
    expect batch.transform(tracedOutOfBounds, source, output)
    let ownedBytes = gpu.memoryStatus().heaps[0].usage
    var sentinel: [1] u32 = [99]
    requireError(try batch.observe(output, sentinel), ShaderFaultError)
    Swag.require(sentinel[0] == 99 and trace.stage == .Submission)
    Swag.require(trace.dispatches == 1 and trace.copies == 1 and trace.submissions == 0 and trace.waits == 0)
    Swag.require(trace.bufferCopies.count == 1 and trace.bufferCopies[0].source == outputHandle)
    Swag.require(trace.bufferCopies[0].bytes == #sizeof(u32) and trace.bufferCopies[0].sourceOffset == 0)
    Swag.require(not batch.ticket.isValid() and batch.commands.isEmpty() and gpu.memoryStatus().heaps[0].usage == ownedBytes)
    requireError(try device.bufferBytes(trace.bufferCopies[0].destination), Errors.BadParameterError)
    assertTraceKernel(ref trace.kernels[0], Swag.Shader.of(tracedOutOfBounds))
    let failed = trace
    expect batch.transform(tracedMap, source, output)
    expect batch.observe(output, sentinel)
    Swag.require(sentinel[0] == 11 and trace.stage == .Complete)
    expect batch.close()
    Swag.require(gpu.memoryStatus().heaps[0].usage == baseline and failed.bufferCopies[0].source == outputHandle)
    requireError(try device.bufferBytes(outputHandle), Errors.BadParameterError)
}

#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    let original = Swag.Shader.of(tracedSyncMap)
    var newerPath = String.from("reloaded/compute.swg")
    var reloaded = deref original
    reloaded.sourceFile = newerPath.toString()
    reloaded.sourceLine = original.sourceLine + 50

    var trace: ComputeDispatchTrace
    var context: ComputeContext
    expect context.open(gpu, ref trace)
    let bind = func||(source: Canvas.ConstElements!{u32}, target: Canvas.Elements!{u32})->TraceMapPush => {source, target, 2}
    let input = [3_u32, 7]
    var output: [2] u32
    expect context.dispatchTransform(original, input, output, bind, 2)
    let earlierSnapshot = trace.commands
    expect context.dispatchTransform(ref reloaded, input, output, bind, 2)
    context.close()

    Swag.require(trace.stats.pipelinesCreated == 0 and trace.stats.pipelineReuses == 1)
    Swag.require(trace.commands.kernels[0].sourceLine == reloaded.sourceLine)
    Swag.require(trace.commands.kernels[0].sourceFile == "reloaded/compute.swg")
    Swag.require(earlierSnapshot.kernels[0].sourceLine == original.sourceLine and earlierSnapshot.kernels[0].sourceFile == original.sourceFile)
    newerPath.clear()
    Swag.require(trace.commands.kernels[0].sourceFile == "reloaded/compute.swg")
}
