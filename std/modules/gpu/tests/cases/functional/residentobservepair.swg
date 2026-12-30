#global private
#global #[Swag.StrictSafety]

using Core, Core.Math.Simd

#[Swag.Shader.Compute(8)]
private func pairAdd(args: ResidentTransform!{u32, u32})
{
    let at = Swag.Shader.globalInvocationId().x
    if at < args.outputCount
    {
        args.output[at] = args.input[at] + 7
    }
}

#[Swag.Shader.Compute(8)]
private func pairWiden(args: ResidentTransform!{u32, U32x2})
{
    let at = Swag.Shader.globalInvocationId().x
    if at < args.outputCount
    {
        args.output[at] = [args.input[at] * 2, at]
    }
}

#[Swag.Shader.Compute(8)]
private func pairFault(args: ResidentTransform!{u32, u32})
{
    args.output[args.outputCount + Swag.Shader.globalInvocationId().x] = 9
}

private func assertPairedCopies(trace: *const ComputeCommandTrace, first, second: u64,
                               firstOffset = 0_u64, secondOffset = 0_u64, shared = false)
{
    Swag.require(trace.stage == .Complete and trace.submissions == 1 and trace.waits == 1)
    Swag.require(trace.copies == 2 and trace.bufferCopies.count == 2 and trace.omittedCopies == 0)
    let left = trace.bufferCopies[0]
    let right = trace.bufferCopies[1]
    Swag.require((left.source == right.source) == shared and left.destination == right.destination and left.destination.isValid())
    Swag.require(left.sourceOffset == firstOffset and left.destinationOffset == 0 and left.bytes == first)
    Swag.require(right.sourceOffset == secondOffset and right.destinationOffset == first and right.bytes == second)
    Swag.require(left.commandIndex < right.commandIndex)
}

internal func verifyResidentObservePair(device: IDevice) fail
{
    var trace: ComputeCommandTrace
    var batch: ResidentCompute
    try batch.open(device, trace: ref trace)
    defer expect batch.close()
    let values = [5_u32, 7, 9]
    let source = try batch.upload(values)
    let left = try batch.createBuffer!{u32}(values.count)
    let right = try batch.createBuffer!{U32x2}(values.count)
    let leftHandle = batch.buffers[1].handle
    let rightHandle = batch.buffers[2].handle
    try batch.transform(pairAdd, source, left)
    try batch.transform(pairWiden, source, right)

    var first: [5] u32 = [123, 123, 123, 123, 123]
    var second: [5] U32x2
    let guard: U32x2 = [99, 99]
    Slice.fill(second, guard)
    try batch.observePair(left, first[1 until 4], right, second[1 until 4])
    Swag.require(Slice.equals(first, [123_u32, 12, 14, 16, 123]))
    Swag.require(second[0].x == 99 and second[0].y == 99 and second[4].x == 99 and second[4].y == 99)
    for result, at in second[1 until 4]
    {
        Swag.require(result.x == values[at] * 2 and result.y == at)
    }
    assertPairedCopies(ref trace, #sizeof(#type [3] u32), #sizeof(#type [3] U32x2))
    Swag.require(trace.dispatches == 2 and trace.transitions.count == 6 and trace.barriers == 6)
    Swag.require(trace.bufferCopies[0].source == leftHandle and trace.bufferCopies[1].source == rightHandle)
    Swag.require(trace.transitions[2].change.before == .ShaderWrite and trace.transitions[2].change.after == .CopySource)
    Swag.require(trace.transitions[4].change.before == .ShaderWrite and trace.transitions[4].change.after == .CopySource)
    let snapshot = trace

    // Buffer copies use byte ranges. Offset three in the combined readback is valid
    // even though the second destination consists of U32x2 elements.
    let odd = try batch.upload([1_u8, 24, 255])
    try batch.transform(pairWiden, left, right)
    var packed: [5] u8 = [66, 66, 66, 66, 66]
    try batch.observePair(odd, packed[1 until 4], right, second[1 until 4])
    Swag.require(Slice.equals(packed, [66_u8, 1, 24, 255, 66]))
    for result, at in second[1 until 4]
    {
        Swag.require(result.x == (values[at] + 7) * 2 and result.y == at)
    }
    Swag.require(second[0].x == 99 and second[0].y == 99 and second[4].x == 99 and second[4].y == 99)
    assertPairedCopies(ref trace, 3, #sizeof(#type [3] U32x2))
    Swag.require(trace.dispatches == 1 and trace.barriers == 5 and trace.transitions[1].change.before == .AnyRead)
    Swag.require(snapshot.bufferCopies[1].destinationOffset == #sizeof(#type [3] u32))
}

#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    expect verifyResidentObservePair(device)
}

#test
{
    let cpu = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(cpu)
    let device: IDevice = cpu
    var trace: ComputeCommandTrace
    var batch, other: ResidentCompute
    expect batch.open(device, trace: ref trace)
    defer expect batch.close()
    expect other.open(device)
    defer expect other.close()

    let source = expect batch.upload([5_u32, 7, 9])
    let left = expect batch.createBuffer!{u32}(3)
    let right = expect batch.createBuffer!{u32}(3)
    let foreign = expect other.createBuffer!{u32}(3)
    expect batch.transform(pairAdd, source, left)
    expect batch.transform(pairAdd, left, right)
    let pending = batch.commands.commands.count
    let memory = device.memoryStatus().heaps[0].usage
    var output: [8] u32
    Slice.fill(output, 99)
    requireError(try batch.observePair(left, output[1 until 3], right, output[4 until 7]), Errors.BadParameterError)
    requireError(try batch.observePair(left, output[1 until 4], right, output[4 to]), Errors.BadParameterError)
    requireError(try batch.observePair(left, output[1 until 4], right, output[3 until 6]), Errors.BadParameterError)
    requireError(try batch.observePair(left, output[1 until 4], left, output[4 until 7]), Errors.BadParameterError)
    requireError(try batch.observePair(left, output[1 until 4], foreign, output[4 until 7]), Errors.BadParameterError)
    Swag.require(Slice.equals(output, [99_u32, 99, 99, 99, 99, 99, 99, 99]))
    Swag.require(batch.commands.commands.count == pending and trace.stage == .Recorded and trace.kernels.count == 2)
    Swag.require(device.memoryStatus().heaps[0].usage == memory)

    // Adjacent, nonoverlapping views of the same host allocation are valid.
    expect batch.observePair(left, output[1 until 4], right, output[4 until 7])
    Swag.require(Slice.equals(output, [99_u32, 12, 14, 16, 19, 21, 23, 99]))
    assertPairedCopies(ref trace, 12, 12)
    expect batch.close()
    expect batch.open(device)
    let live = expect batch.createBuffer!{u32}(3)
    requireError(try batch.observePair(live, output[1 until 4], right, output[4 until 7]), Errors.BadParameterError)
    Swag.require(batch.commands.isEmpty() and Slice.equals(output, [99_u32, 12, 14, 16, 19, 21, 23, 99]))
}

#test
{
    let cpu = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(cpu)
    let device: IDevice = cpu
    var trace: ComputeCommandTrace
    var batch: ResidentCompute
    expect batch.open(device, trace: ref trace)
    defer expect batch.close()
    let source = expect batch.upload([5_u32, 7, 9])
    let left = expect batch.createBuffer!{u32}(3)
    let right = expect batch.createBuffer!{u32}(3)

    expect batch.transform(pairAdd, source, left)
    expect batch.transform(pairFault, source, right)
    var first: [3] u32 = [11, 12, 13]
    var second: [3] u32 = [21, 22, 23]
    let used = device.memoryStatus().heaps[0].usage
    requireError(try batch.observePair(left, first, right, second), ShaderFaultError)
    Swag.require(Slice.equals(first, [11_u32, 12, 13]) and Slice.equals(second, [21_u32, 22, 23]))
    Swag.require(batch.commands.isEmpty() and not batch.ticket.isValid() and device.memoryStatus().heaps[0].usage == used)
    Swag.require(trace.stage == .Submission and trace.submissions == 0 and trace.waits == 0 and trace.bufferCopies.count == 2)
    let failed = trace
    Swag.require(failed.bufferCopies[0].destination == failed.bufferCopies[1].destination)
    requireError(try cpu.bufferBytes(failed.bufferCopies[0].destination), Errors.BadParameterError)

    expect batch.transform(pairAdd, source, left)
    expect batch.transform(pairAdd, left, right)
    expect batch.observePair(left, first, right, second)
    Swag.require(Slice.equals(first, [12_u32, 14, 16]) and Slice.equals(second, [19_u32, 21, 23]))
    assertPairedCopies(ref trace, 12, 12)
    Swag.require(failed.stage == .Submission and failed.bufferCopies[1].destinationOffset == 12)
}

internal func verifyResidentRangePairs(device: IDevice) fail
{
    var trace: ComputeCommandTrace
    var batch: ResidentCompute
    try batch.open(device, trace: ref trace)
    defer expect batch.close()
    let source = try batch.upload([5_u32, 7, 9, 13, 17, 19, 23])
    let output = try batch.createBuffer!{u32}(7)
    let target = batch.buffers[1].handle
    var host: [8] u32
    Slice.fill(host, 99)
    try batch.transform(pairAdd, source, output)
    let pending = batch.commands.commands.count
    let used = device.memoryStatus().heaps[0].usage
    requireError(try batch.observePair(output, 1, host[1 until 4], output, 3, host[3 until 6]), Errors.BadParameterError)
    requireError(try batch.observePair(output, 1, host[1 until 4], output, 6, host[4 until 7]), Errors.BadParameterError)
    requireError(try batch.observePair(output, 7, host[until 0], output, Swag.U64.Max, host[until 0]), Errors.BadParameterError)
    Swag.require(batch.commands.commands.count == pending and trace.stage == .Recorded)
    Swag.require(device.memoryStatus().heaps[0].usage == used)
    Swag.require(Slice.equals(host, [99_u32, 99, 99, 99, 99, 99, 99, 99]))

    // Overlapping source ranges share an observation. Adjacent host destinations are valid.
    try batch.observePair(output, 1, host[1 until 4], output, 3, host[4 until 7])
    Swag.require(Slice.equals(host, [99_u32, 14, 16, 20, 20, 24, 26, 99]))
    assertPairedCopies(ref trace, 12, 12, firstOffset: 4, secondOffset: 12, shared: true)
    Swag.require(trace.bufferCopies[0].source == target and trace.dispatches == 1 and trace.barriers == 3)
    let enter = trace.transitions[1]
    let leave = trace.transitions[2]
    Swag.require(enter.change.buffer == target and enter.change.before == .ShaderWrite and enter.change.after == .CopySource)
    Swag.require(leave.change.buffer == target and leave.change.before == .CopySource and leave.change.after == .AnyRead)
    Swag.require(enter.commandIndex < trace.bufferCopies[0].commandIndex and leave.commandIndex > trace.bufferCopies[1].commandIndex)

    // Odd byte starts and an odd second destination offset use the actual unpadded ranges.
    let bytes = try batch.upload([2_u8, 3, 5, 7, 11, 13, 17, 19])
    var packed: [7] u8 = [66, 66, 66, 66, 66, 66, 66]
    try batch.observePair(bytes, 1, packed[1 until 4], bytes, 5, packed[4 until 6])
    Swag.require(Slice.equals(packed, [66_u8, 3, 5, 7, 13, 17, 66]))
    assertPairedCopies(ref trace, 3, 2, firstOffset: 1, secondOffset: 5, shared: true)
    Swag.require(trace.barriers == 2 and trace.dispatches == 0)

    try batch.observePair(bytes, 5, packed[1 until 4], output, 4, host[1 until 2])
    Swag.require(Slice.equals(packed, [66_u8, 13, 17, 19, 13, 17, 66]) and host[1] == 24)
    assertPairedCopies(ref trace, 3, 4, firstOffset: 5, secondOffset: 16)
    Swag.require(trace.barriers == 4 and trace.dispatches == 0)

    // Empty ranges still validate ownership and bounds and retire a pending recording.
    try batch.transform(pairAdd, source, output)
    try batch.observePair(source, source.count, host[until 0], output, output.count, host[until 0])
    Swag.require(trace.stage == .Complete and trace.submissions == 1 and trace.waits == 1)
    Swag.require(trace.dispatches == 1 and trace.copies == 0 and trace.bufferCopies.isEmpty())
    Swag.require(batch.commands.isEmpty() and not batch.ticket.isValid())

    // An empty slice inside another destination does not overlap its bytes.
    try batch.observePair(source, source.count, host[3 until 3], output, 2, host[2 until 5])
    Swag.require(Slice.equals(host[2 until 5], [16_u32, 20, 24]))
    Swag.require(trace.submissions == 1 and trace.waits == 1 and trace.copies == 1 and trace.barriers == 2)
    let right = trace.bufferCopies[0]
    Swag.require(right.source == target and right.sourceOffset == 8 and right.destinationOffset == 0 and right.bytes == 12)

    try batch.observePair(output, 6, host[6 until 7], bytes, bytes.count, packed[until 0])
    Swag.require(host[6] == 30 and trace.copies == 1 and trace.barriers == 2)
    let left = trace.bufferCopies[0]
    Swag.require(left.source == target and left.sourceOffset == 24 and left.destinationOffset == 0 and left.bytes == 4)
}

#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    expect verifyResidentRangePairs(device)
}

#test
{
    let software = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(software)
    let device: IDevice = software
    var trace: ComputeCommandTrace
    var batch, other: ResidentCompute
    expect batch.open(device, trace: ref trace)
    defer expect batch.close()
    expect other.open(device)
    defer expect other.close()
    let source = expect batch.upload([5_u32, 7, 9])
    let target = expect batch.createBuffer!{u32}(3)
    let foreign = expect other.createBuffer!{u32}(3)
    var first: [1] u32 = [11]
    var second: [1] u32 = [21]
    requireError(try batch.observePair(foreign, 0, first[until 0], target, 0, second[until 0]), Errors.BadParameterError)
    expect batch.observePair(target, 3, first[until 0], target, 3, second[until 0])
    Swag.require(software.stats().submissions == 0 and trace.bufferCopies.isEmpty())

    let used = device.memoryStatus().heaps[0].usage
    expect batch.transform(pairFault, source, target)
    requireError(try batch.observePair(target, 1, first, target, 2, second), ShaderFaultError)
    Swag.require(first[0] == 11 and second[0] == 21 and batch.commands.isEmpty() and not batch.ticket.isValid())
    Swag.require(trace.stage == .Submission and trace.submissions == 0 and trace.waits == 0)
    Swag.require(trace.bufferCopies.count == 2 and trace.barriers == 3)
    let copy = trace.bufferCopies[0]
    Swag.require(copy.source == trace.bufferCopies[1].source and copy.destination == trace.bufferCopies[1].destination)
    requireError(try software.bufferBytes(copy.destination), Errors.BadParameterError)
    Swag.require(device.memoryStatus().heaps[0].usage == used)

    expect batch.transform(pairAdd, source, target)
    expect batch.observePair(target, 1, first, target, 2, second)
    Swag.require(first[0] == 14 and second[0] == 16)
    assertPairedCopies(ref trace, 4, 4, firstOffset: 4, secondOffset: 8, shared: true)

    expect batch.transform(pairAdd, source, target)
    let ticket = expect batch.submit()
    requireError(try batch.observePair(target, 3, first[until 0], target, 3, second[until 0]), Errors.BadParameterError)
    Swag.require(batch.ticket == ticket and first[0] == 14 and second[0] == 16)
    expect batch.wait()
}
