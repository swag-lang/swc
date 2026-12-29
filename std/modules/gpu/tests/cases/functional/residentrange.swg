#global private
#global #[Swag.StrictSafety]

using Core

#[Swag.Shader.Compute(8)]
func rangeAdd(push: ResidentTransform!{u32, u32})
{
    let at = Swag.Shader.globalInvocationId().x
    if at < push.outputCount
    {
        push.output[at] = push.input[at] + 7
    }
}

#[Swag.Shader.Compute(8)]
func rangeFault(push: ResidentTransform!{u32, u32})
{
    push.output[push.outputCount + Swag.Shader.globalInvocationId().x] = 9
}

func checkRangeCopy(trace: *const ComputeCommandTrace, handle: BufferHandle, start, bytes: u64, state: ResourceState)
{
    Swag.require(trace.stage == .Complete and trace.submissions == 1 and trace.waits == 1)
    Swag.require(trace.copies == 1 and trace.bufferCopies.count == 1 and trace.omittedCopies == 0)
    let copy = trace.bufferCopies[0]
    Swag.require(copy.source == handle and copy.destination.isValid() and copy.source != copy.destination)
    Swag.require(copy.sourceOffset == start and copy.destinationOffset == 0 and copy.bytes == bytes)
    var transitions: u32
    for barrier in trace.transitions where barrier.change.buffer == handle and
                                            (barrier.change.before == .CopySource or barrier.change.after == .CopySource)
    {
        if barrier.change.after == .CopySource
        {
            Swag.require(barrier.change.before == state and barrier.commandIndex < copy.commandIndex)
        }
        else
        {
            Swag.require(barrier.change.before == .CopySource and barrier.change.after == .AnyRead and barrier.commandIndex > copy.commandIndex)
        }
        transitions += 1
    }
    Swag.require(transitions == 2 and trace.barriers == (state == .ShaderWrite ? 3 : 2))
}

internal func verifyResidentRange(device: IDevice) fail
{
    var trace: ComputeCommandTrace
    var batch: ResidentCompute
    try batch.open(device, trace: ref trace)
    defer expect batch.close()
    let packed = try batch.upload([2_u8, 3, 5, 7, 11, 13, 17])
    let packedHandle = batch.buffers[0].handle
    var output: [5] u8 = [66, 66, 66, 66, 66]
    try batch.observe(packed, 1, output[1 until 4])
    Swag.require(Slice.equals(output, [66_u8, 3, 5, 7, 66]))
    checkRangeCopy(ref trace, packedHandle, 1, 3, .AnyRead)

    var bytes = [101_u8, 102, 103]
    try batch.update(packed, 3, bytes)
    Slice.fill(bytes, 77)
    try batch.update(packed, packed.count, bytes[until 0])
    Swag.require(trace.stage == .Complete and trace.bufferCopies[0].sourceOffset == 1)
    try batch.observe(packed, 2, output)
    Swag.require(Slice.equals(output, [5_u8, 101, 102, 103, 17]))
    checkRangeCopy(ref trace, packedHandle, 2, 5, .AnyRead)

    let source = try batch.upload([1_u32, 3, 5, 7, 9, 11, 13])
    let target = try batch.createBuffer!{u32}(7)
    let targetHandle = batch.buffers[2].handle
    var result: [5] u32 = [99, 99, 99, 99, 99]
    try batch.transform(rangeAdd, source, target)
    let pending = batch.commands.commands.count
    requireError(try batch.update(source, 2, [41_u32]), Errors.BadParameterError)
    requireError(try batch.observe(target, 5, result[1 until 4]), Errors.BadParameterError)
    requireError(try batch.observe(target, Swag.U64.Max, result[until 0]), Errors.BadParameterError)
    requireError(try batch.observe(target, result), Errors.BadParameterError)
    Swag.require(batch.commands.commands.count == pending and trace.stage == .Recorded)
    Swag.require(Slice.equals(result, [99_u32, 99, 99, 99, 99]))

    try batch.observe(target, 2, result[1 until 4])
    Swag.require(Slice.equals(result, [99_u32, 12, 14, 16, 99]))
    checkRangeCopy(ref trace, targetHandle, 8, 12, .ShaderWrite)
    Swag.require(trace.dispatches == 1 and trace.bufferCopies[0].commandIndex > trace.kernels[0].commandIndex)

    try batch.update(source, 2, [41_u32, 43, 47])
    try batch.transform(rangeAdd, source, target)
    try batch.observe(target, target.count, result[until 0])
    Swag.require(trace.stage == .Complete and trace.submissions == 1 and trace.waits == 1)
    Swag.require(trace.dispatches == 1 and trace.copies == 0 and trace.bufferCopies.isEmpty())
    Swag.require(batch.commands.isEmpty() and not batch.ticket.isValid())

    requireError(try batch.update(source, Swag.U64.Max, [1_u32]), Errors.BadParameterError)
    requireError(try batch.update(source, source.count, [1_u32]), Errors.BadParameterError)
    requireError(try batch.update(source, cast(u64, source.count) + 1, result[until 0]), Errors.BadParameterError)
    try batch.observe(target, 2, result[1 until 4])
    Swag.require(Slice.equals(result, [99_u32, 48, 50, 54, 99]))
    checkRangeCopy(ref trace, targetHandle, 8, 12, .AnyRead)

    var full: [7] u32
    try batch.observe(target, full)
    Swag.require(Slice.equals(full, [8_u32, 10, 48, 50, 54, 18, 20]))
    checkRangeCopy(ref trace, targetHandle, 0, 28, .AnyRead)
}

#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    expect verifyResidentRange(device)
}

#test
{
    let software = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(software)
    let otherDevice = expect CpuDevice.open()
    defer CpuDevice.close(otherDevice)
    let device: IDevice = software
    let foreignQueue: IDevice = otherDevice
    var batch, other: ResidentCompute
    expect batch.open(device)
    defer expect batch.close()
    expect other.open(device)
    defer expect other.close()
    let source = expect batch.upload([2_u32, 5, 11])
    let target = expect batch.createBuffer!{u32}(3)
    let foreign = expect other.createBuffer!{u32}(3)
    var output: [1] u32 = [99]

    requireError(try batch.observe(foreign, 1, output), Errors.BadParameterError)
    requireError(try batch.update(foreign, 1, [9_u32]), Errors.BadParameterError)
    expect batch.transform(rangeAdd, source, target)
    let ticket = expect batch.submit()
    Swag.require(ticket.isValid() and batch.commands.isEmpty())
    requireError(try foreignQueue.wait(ticket), Errors.BadParameterError)
    Swag.require(not foreignQueue.isComplete(ticket))
    requireError(try batch.update(source, 1, [9_u32]), Errors.BadParameterError)
    requireError(try batch.observe(target, 1, output), Errors.BadParameterError)
    requireError(try batch.update(source, source.count, output[until 0]), Errors.BadParameterError)
    requireError(try batch.observe(target, target.count, output[until 0]), Errors.BadParameterError)
    Swag.require(output[0] == 99 and batch.ticket == ticket)

    expect batch.wait()
    Swag.require(device.isComplete(ticket))
    expect batch.update(source, 1, [9_u32])
    expect batch.transform(rangeAdd, source, target)
    expect batch.observe(target, 1, output)
    Swag.require(output[0] == 16)

    expect batch.close()
    expect batch.open(device)
    requireError(try batch.observe(target, 1, output), Errors.BadParameterError)
    requireError(try batch.update(source, 1, [19_u32]), Errors.BadParameterError)
    Swag.require(batch.commands.isEmpty() and output[0] == 16)
}

#test
{
    let software = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(software)
    let device: IDevice = software
    var trace: ComputeCommandTrace
    var batch: ResidentCompute
    expect batch.open(device, trace: ref trace)
    defer expect batch.close()
    let source = expect batch.upload([2_u32, 5, 11])
    let target = expect batch.createBuffer!{u32}(3)
    var output: [1] u32 = [99]
    let used = device.memoryStatus().heaps[0].usage

    expect batch.transform(rangeFault, source, target)
    requireError(try batch.observe(target, 1, output), ShaderFaultError)
    Swag.require(output[0] == 99 and batch.commands.isEmpty() and not batch.ticket.isValid())
    Swag.require(trace.stage == .Submission and trace.submissions == 0 and trace.waits == 0)
    Swag.require(trace.bufferCopies.count == 1 and trace.bufferCopies[0].sourceOffset == 4 and trace.bufferCopies[0].bytes == 4)
    requireError(try software.bufferBytes(trace.bufferCopies[0].destination), Errors.BadParameterError)
    Swag.require(device.memoryStatus().heaps[0].usage == used)

    expect batch.update(source, 1, [19_u32])
    expect batch.transform(rangeAdd, source, target)
    expect batch.observe(target, 1, output)
    Swag.require(output[0] == 26 and trace.submissions == 1 and trace.waits == 1)
}
