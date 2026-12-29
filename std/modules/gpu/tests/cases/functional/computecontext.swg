#global private
#global #[Swag.StrictSafety]

using Core

struct FillPush
{
    descriptor: u32
    count:      u32
}

#[Swag.Shader.Compute(4)]
func fill(push: FillPush)
{
    let index = Swag.Shader.globalInvocationId().x
    if index < push.count
    {
        Swag.Shader.buffer!{u32}(0, 2, push.descriptor)[index] = 100 + 3 * index
    }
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

    const Count = 13_u32
    const Bytes = cast(u64, Count) * #sizeof(u32)
    let buffer  = expect gpu.createBuffer({size: Bytes, usage: .Storage | .CopySource}, [])
    defer gpu.destroyBuffer(buffer)
    requireError(try gpu.createBufferDescriptor(buffer, 4, Swag.U64.Max))
    let entry = expect gpu.createBufferDescriptor(buffer, 0, Bytes)
    defer gpu.destroyDescriptor(entry)
    let readback = expect gpu.createBuffer({size: Bytes, usage: .CopyDest, memory: .Readback}, [])
    defer gpu.destroyBuffer(readback)

    let shader = Swag.shaderOf(fill)
    let push   = FillPush{entry.index, Count}
    var commands: CommandList
    expect context.dispatch(ref commands, fill, push, 0)
    Swag.require(trace.stage == .Empty and trace.stats.recordedDispatches == 0)
    requireError(try context.dispatchCode(ref commands, shader, Count, Count))
    let tooWide = gpu.features().maxDispatchGroups[0] * shader.workgroup[0] + 1
    requireError(try context.dispatchCode(ref commands, shader, push, tooWide))
    Swag.require(commands.isEmpty())

    commands.barrier(Barrier.ofBuffer(buffer, .AnyRead, .ShaderWrite))
    expect context.dispatch(ref commands, fill, push, Count)
    Swag.require(trace.stage == .Recorded and trace.stats.pipelinesCreated == 1)
    Swag.require(trace.stats.recordedDispatches == 1 and trace.stats.submissions == 0)
    Swag.require(trace.groups[0] == commands.commands.backPtr().groups[0] and trace.extent[0] == Count)
    Swag.require(trace.barriers == 0 and trace.copies == 0)
    Swag.require(trace.shader == shader.name and trace.device == gpu.features().name)
    Swag.require(trace.sourceFile == shader.sourceFile and trace.sourceLine == shader.sourceLine)
    Swag.require(trace.sourceColumn == shader.sourceColumn and trace.sourceLine > 0 and trace.sourceColumn > 0)
    Swag.require(Utf8.endsWith(trace.sourceFile.toString(), "computecontext.swg"))
    commands.barrier(Barrier.ofBuffer(buffer, .ShaderWrite, .ShaderWrite))
    expect context.dispatchCode(ref commands, shader, push, Count)
    Swag.require(trace.stage == .Recorded and trace.stats.pipelineReuses == 1)
    Swag.require(trace.stats.pipelinesCreated == 0 and trace.stats.recordedDispatches == 1)
    commands.barrier(Barrier.ofBuffer(buffer, .ShaderWrite, .CopySource))
    commands.copyBuffer(buffer, 0, readback, 0, Bytes)

    var bound: PipelineHandle
    var dispatches = 0
    for command in commands.commands
    {
        switch command.kind
        {
        case .SetPipeline:
            if bound.isValid()
            {
                Swag.require(bound == command.pipeline)
            }
            bound = command.pipeline
        case .Dispatch:
            Swag.require(command.groups[0] == 4)
            dispatches += 1
        default:
            break
        }
    }

    Swag.require(bound.isValid() and dispatches == 2)
    var invalid: CommandList
    invalid.dispatch(gpu.features().maxDispatchGroups[0] + 1)
    requireError(try gpu.submit({lists: [ref commands, ref invalid]}))
    Swag.require(device.stats().submissions == 0)
    invalid.clear()
    expect gpu.wait(expect gpu.submit({lists: [ref commands, ref invalid]}))
    expect gpu.invalidateBuffer(readback, 0, Bytes)
    let values = expect gpu.mapBuffer(readback)
    for index in Count
    {
        Swag.require(Slice.loadAt!{u32}(values, cast(u64, index) * 4) == 100 + 3 * index)
    }
}

struct AddPush
{
    values: Canvas.Elements!{u32}
    count:  u32
}

#[Swag.Shader.Compute(4)]
func add(push: AddPush)
{
    let index = Swag.Shader.globalInvocationId().x
    if index < push.count
    {
        push.values[index] += 10
    }
}

#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    var trace: ComputeDispatchTrace
    var context: ComputeContext
    expect context.open(device, ref trace)
    defer context.close()

    var values: [3] u32 = [5, 6, 7]
    let bind = func||(buffer: Canvas.Elements!{u32})->AddPush => {buffer, 3}
    expect context.dispatchToBuffer(add, values, bind)
    Swag.require(trace.stage == .Complete and trace.stats.recordedDispatches == device.stats().dispatches)
    Swag.require(trace.stats.submissions == device.stats().submissions and trace.stats.waits == 1)
    Swag.require(trace.barriers == 2 and trace.copies == 1)
    Swag.require(trace.stats.uploadBytes == 12 and trace.stats.readbackBytes == 12)
    Swag.require(values[0] == 15 and values[1] == 16 and values[2] == 17)

    let bytes  = Slice.asMutableBytes(values)
    let shader = Swag.shaderOf(add, AddPush)
    requireError(try context.dispatchBufferBytes(shader, bytes[until 11], bind, 3))
    Swag.require(trace.stage == .Preflight and trace.stats.recordedDispatches == 0)
    Swag.require(values[0] == 15 and values[1] == 16 and values[2] == 17)
    let tooWide = cast(IDevice, device).features().maxDispatchGroups[0] * shader.workgroup[0] + 1
    requireError(try context.dispatchBufferBytes(shader, bytes, bind, tooWide))
    Swag.require(values[0] == 15 and values[1] == 16 and values[2] == 17)
    expect context.dispatchBufferBytes(shader, bytes, bind, 3)
    Swag.require(trace.stage == .Complete and trace.stats.pipelineReuses == 1)
    Swag.require(trace.stats.pipelinesCreated == 0 and trace.stats.submissions == 1)
    Swag.require(values[0] == 25 and values[1] == 26 and values[2] == 27)

    expect context.dispatchWriteBytes(shader, bytes, bind, 3)
    Swag.require(trace.stage == .Complete and trace.stats.pipelineReuses == 1)
    Swag.require(trace.stats.uploadBytes == 0 and trace.stats.readbackBytes == 12)
    Swag.require(values[0] == 10 and values[1] == 10 and values[2] == 10)

    let stats = context.stats()
    Swag.require(stats.recordedDispatches == 3 and stats.pipelinesCreated == 1 and stats.pipelineReuses == 2)
    Swag.require(stats.uploadBytes == 24 and stats.readbackBytes == 36)
    Swag.require(stats.submissions == 3 and stats.waits == 3)
}


// Round workgroups and check byte ranges without overflowing intermediates.
#test
{
    var shader = deref Swag.Shader.of(fill)
    shader.workgroup = [7, 1, 1]
    let features = DeviceFeatures{maxDispatchGroups: [Swag.U32.Max, Swag.U32.Max, Swag.U32.Max],
                                  maxPushConstantBytes: 128, storageBuffers: true, maxStorageBufferBytes: 8}
    let groups = expect checkComputeDispatch(features, ref shader, #sizeof(FillPush), [Swag.U32.Max - 3, 1, 1])
    Swag.require(groups[0] == (Swag.U32.Max - 3) / 7)
    requireError(try checkComputeDispatch(features, ref shader, #sizeof(FillPush), [Swag.U32.Max, 1, 1]))

    let size = expect computeStorageSize(features, 2, 4)
    Swag.require(size == 8)
    requireError(try computeStorageSize(features, Swag.U64.Max, 4))
    requireError(try storageDescriptorRange(16, 8, 0, 7))
    let remaining = expect storageDescriptorRange(16, 8, 0, 8)
    Swag.require(remaining == 8)
}

struct TransformPush
{
    source: Canvas.ConstElements!{u32}
    target: Canvas.Elements!{u32}
    count:  u32
}

#[Swag.Shader.Compute(4)]
func copyWithOffset(push: TransformPush)
{
    let index = Swag.Shader.globalInvocationId().x
    if index < push.count
    {
        push.target[index] = push.source[index] + 10
    }
}

#[Swag.Shader.Compute]
func writePastTheResult(push: TransformPush)
{
    push.target[0] = push.source[0]
    push.target[32] = 1
}

// Failing to bind the output releases both temporary allocations and the input descriptor.
#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    var trace: ComputeDispatchTrace
    var context: ComputeContext
    expect context.open(gpu, ref trace)
    defer context.close()

    let table = cast(u32, DescriptorKind.Buffer)
    let capacity = device.tableSizes[table]
    device.tableSizes[table] = 2
    let before = gpu.memoryStatus().heaps[0].usage
    let bind = func||(source: Canvas.ConstElements!{u32}, target: Canvas.Elements!{u32})->TransformPush => {source, target, 3}
    let input: [3] u32 = [1, 2, 3]
    var values: [3] u32 = [90, 91, 92]
    requireError(try context.transformBuffer(copyWithOffset, input, values, bind), Swag.SystemError)
    Swag.require(trace.stage == .Allocation and trace.stats.pipelinesCreated == 1)
    Swag.require(trace.stats.recordedDispatches == 0 and trace.barriers == 0 and trace.copies == 0)
    Swag.require(trace.stats.submissions == 0 and trace.stats.waits == 0 and trace.stats.readbackBytes == 0)
    Swag.require(values[0] == 90 and values[1] == 91 and values[2] == 92)
    Swag.require(gpu.memoryStatus().heaps[0].usage == before and device.stats().submissions == 0)
    Swag.require(device.tableFree[table].count == 1)

    device.tableSizes[table] = capacity
    expect context.transformBuffer(copyWithOffset, input, values, bind)
    Swag.require(values[0] == 11 and values[1] == 12 and values[2] == 13)
}

// Writes made by a faulting submission are never published to the caller's slice.
#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    var trace: ComputeDispatchTrace
    var context: ComputeContext
    expect context.open(gpu, ref trace)
    defer context.close()

    let before = gpu.memoryStatus().heaps[0].usage
    let bind = func||(source: Canvas.ConstElements!{u32}, target: Canvas.Elements!{u32})->TransformPush => {source, target, 1}
    let input: [1] u32 = [1]
    var values: [1] u32 = [90]
    requireError(try context.transformBuffer(writePastTheResult, input, values, bind), ShaderFaultError)
    Swag.require(trace.stage == .Submission and trace.stats.recordedDispatches == 1)
    Swag.require(trace.barriers == 2 and trace.copies == 1)
    Swag.require(trace.stats.submissions == 0 and trace.stats.waits == 0 and trace.stats.readbackBytes == 0)
    Swag.require(values[0] == 90)
    Swag.require(gpu.memoryStatus().heaps[0].usage == before and context.stats().readbackBytes == 0)

    expect context.transformBuffer(copyWithOffset, input, values, bind)
    Swag.require(values[0] == 11)
}

// Failure during host readback after a successful submission also preserves the destination.
#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    var trace: ComputeDispatchTrace
    var context: ComputeContext
    expect context.open(gpu, ref trace)
    defer context.close()

    let before = gpu.memoryStatus().heaps[0].usage
    let bind = func|device|(source: Canvas.ConstElements!{u32}, target: Canvas.Elements!{u32})->TransformPush
    {
        // Allow the transfer to run while faulting the following invalidate call.
        for buffer in device.buffers.items where buffer.live and buffer.desc.memory == .Readback
        {
            buffer.desc.memory = .Upload
        }

        return {source, target, 1}
    }
    let input: [1] u32 = [1]
    var values: [1] u32 = [90]
    requireError(try context.transformBuffer(copyWithOffset, input, values, bind), Errors.BadParameterError,
                 "the invalidated range is not in a buffer of readback memory")
    Swag.require(trace.stage == .Readback and trace.stats.recordedDispatches == 1)
    Swag.require(trace.barriers == 2 and trace.copies == 1)
    Swag.require(trace.stats.submissions == 1 and trace.stats.waits == 1 and trace.stats.readbackBytes == 0)
    Swag.require(values[0] == 90 and device.stats().submissions == 1)
    Swag.require(gpu.memoryStatus().heaps[0].usage == before and context.stats().readbackBytes == 0)
}

// Packed slices can start at any host byte address. Validate both layouts before preparing a pipeline.
#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    var context: ComputeContext
    expect context.open(device)
    defer context.close()

    var input, output: [13] u8
    input[0]  = 55
    output[0] = 71
    let source = input[1 to]
    let result = output[1 to]
    for i in 3_u64
    {
        Slice.storeAt(source, i * 4, cast(u32, i) + 1)
    }

    let shader = Swag.Shader.of(copyWithOffset)
    let bind = func||(source: Canvas.ConstElements!{u32}, target: Canvas.Elements!{u32})->TransformPush => {source, target, 3}
    requireError(try context.dispatchTransformBytes(shader, source[until 11], result, bind, 3),
                 Errors.BadParameterError, "The input byte count is not a whole number of compute buffer elements")
    requireError(try context.dispatchTransformBytes(shader, source, result[until 11], bind, 3),
                 Errors.BadParameterError, "The output byte count is not a whole number of compute buffer elements")
    Swag.require(context.stats().pipelinesCreated == 0 and device.stats().submissions == 0)
    for byte in result
    {
        Swag.require(byte == 0)
    }

    expect context.dispatchTransformBytes(shader, source, result, bind, 3)
    for i in 3_u64
    {
        Swag.require(Slice.loadAt!{u32}(source, i * 4) == cast(u32, i) + 1)
        Swag.require(Slice.loadAt!{u32}(result, i * 4) == cast(u32, i) + 11)
    }
    Swag.require(input[0] == 55 and output[0] == 71)
}

private struct BinaryPush
{
    left:   Canvas.ConstElements!{u32}
    right:  Canvas.ConstElements!{u32}
    output: Canvas.Elements!{u32}
    count:  u32
}

#[Swag.Shader.Compute(4)]
private func combineInputs(push: BinaryPush)
{
    let index = Swag.Shader.globalInvocationId().x
    if index < push.count
    {
        push.output[index] = push.left[index] + 2 * push.right[index]
    }
}

#[Swag.Shader.Compute]
private func combinePastOutput(push: BinaryPush)
{
    push.output[0] = push.left[0] + push.right[0]
    push.output[32] = 1
}

#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    var context: ComputeContext
    expect context.open(gpu)
    defer context.close()

    let input: [6] u32 = [1, 2, 3, 4, 5, 6]
    var output: [5] u32 = [90, 91, 92, 93, 94]
    let bind = func||(left, right: Canvas.ConstElements!{u32}, target: Canvas.Elements!{u32})->BinaryPush => {left, right, target, 5}
    let before = gpu.memoryStatus().heaps[0].usage
    let table = cast(u32, DescriptorKind.Buffer)
    let capacity = device.tableSizes[table]
    device.tableSizes[table] = 3
    requireError(try context.transformBuffer(combineInputs, input[until 5], input[1 to], output, bind), Swag.SystemError)
    Swag.require(context.stats().submissions == 0 and gpu.memoryStatus().heaps[0].usage == before)
    Swag.require(device.tableFree[table].count == 2)

    device.tableSizes[table] = capacity
    requireError(try context.transformBuffer(combinePastOutput, input[until 5], input[1 to], output, bind), ShaderFaultError)
    for value, index in output
    {
        Swag.require(value == 90 + cast(u32, index))
    }
    Swag.require(context.stats().readbackBytes == 0 and gpu.memoryStatus().heaps[0].usage == before)

    expect context.transformBuffer(combineInputs, input[until 5], input[1 to], output, bind)
    for value, index in output
    {
        Swag.require(value == 5 + 3 * cast(u32, index))
    }
    for value, index in input
    {
        Swag.require(value == 1 + cast(u32, index))
    }
    let stats = context.stats()
    Swag.require(stats.readbackBytes == 20 and stats.submissions == 1 and stats.waits == 1)
    Swag.require(stats.pipelinesCreated == 2 and stats.pipelineReuses == 1)
    Swag.require(gpu.memoryStatus().heaps[0].usage == before)
}
