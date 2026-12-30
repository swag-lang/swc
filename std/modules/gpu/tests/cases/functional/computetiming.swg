#global private
#global #[Swag.StrictSafety]

using Core, Vulkan

private struct TimedPush
{
    source: Gpu.Canvas.ConstElements!{u32}
    target: Gpu.Canvas.Elements!{u32}
    count:  u32
}

#[Swag.Shader.Compute(4)]
private func timedTransform(push: TimedPush)
{
    let at = Swag.Shader.globalInvocationId().x
    if at < push.count
    {
        push.target[at] = push.source[at] + 7
    }
}

#[Swag.Shader.Compute(4)]
private func timedResident(push: ResidentTransform!{u32, u32})
{
    let at = Swag.Shader.globalInvocationId().x
    if at < push.outputCount
    {
        push.output[at] = push.input[at] + 7
    }
}

private func bindTiming(source: Gpu.Canvas.ConstElements!{u32}, target: Gpu.Canvas.Elements!{u32})->TimedPush
{
    return {source, target, 5}
}

#test
{
    // Reject invalid or ambiguous clocks, allow a measured zero, and subtract ticks
    // before loss of precision can occur during conversion of absolute timestamps.
    let simple = computeTimestampDuration(7, 10, 255, 2.0, 10)
    Swag.require(simple.available and simple.elapsedNs == 6)
    let wrap = computeTimestampDuration(249, 3, 255, 1.5, 15)
    let extraneousBits = computeTimestampDuration(249, 259, 255, 1.5, 15)
    Swag.require(wrap.available and wrap.elapsedNs == 15)
    Swag.require(extraneousBits.available and extraneousBits.elapsedNs == wrap.elapsedNs)
    let nearLimit = computeTimestampDuration(Swag.U64.Max - 3, 5, Swag.U64.Max, 1.0, 12)
    Swag.require(nearLimit.available and nearLimit.elapsedNs == 9)
    let same = computeTimestampDuration(Swag.U64.Max, Swag.U64.Max, Swag.U64.Max, 1.0, 1)
    Swag.require(same.available and same.elapsedNs == 0)
    Swag.require(not computeTimestampDuration(2, 4, 0, 1.0, 10).available)
    Swag.require(not computeTimestampDuration(2, 4, 255, 0.0, 10).available)
    Swag.require(not computeTimestampDuration(1, 2, 255, 1.0, 128).available)
    Swag.require(not computeTimestampDuration(1, 201, 255, 1.0, 10).available)
}

#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    Swag.require(gpu.features().timestamps)
    let clock = device.clock

    var trace: ComputeDispatchTrace
    var context: ComputeContext
    expect context.open(gpu, ref trace)
    var output: [5] u32
    let input = [1_u32, 2, 3, 4, 5]
    expect context.transformBuffer(timedTransform, input, output, ref bindTiming)
    Swag.require(trace.commands.timing.state == .Disabled and trace.commands.timing.timestampWrites == 0)
    context.close()

    expect context.open(gpu, ref trace, measureGpu: true)
    var list: CommandList
    expect context.dispatch(ref list, timedTransform, TimedPush{}, 5)
    Swag.require(trace.commands.stage == .Recorded and trace.commands.timing.state == .Unsubmitted)
    for command in list.commands
    {
        Swag.require(command.kind != .ResetQueries and command.kind != .WriteTimestamp)
    }
    expect context.dispatch(ref list, timedTransform, TimedPush{}, 0)
    Swag.require(trace.commands.stage == .Empty and trace.commands.timing.state == .Unsubmitted)
    expect context.transformBuffer(timedTransform, input, output, ref bindTiming)
    Swag.require(Slice.equals(output, [8_u32, 9, 10, 11, 12]))
    Swag.require(trace.commands.stage == .Complete and trace.commands.timing.state == .Unsupported)
    Swag.require(trace.commands.timing.timestampWrites == 0 and trace.commands.timing.elapsedNs == 0)
    context.close()

    var recorded: ComputeCommandTrace
    var batch: ResidentCompute
    expect batch.open(gpu, trace: ref recorded, measureGpu: true)
    Swag.require(not (expect batch.submit()).isValid() and recorded.timing.state == .Unsubmitted)
    let source = expect batch.upload(input)
    let target = expect batch.createBuffer!{u32}(input.count)
    expect batch.transform(timedResident, source, target)
    Swag.require(recorded.timing.state == .Unsubmitted and recorded.timing.timestampWrites == 0)
    expect batch.observe(target, output)
    expect batch.close()
    Swag.require(Slice.equals(output, [8_u32, 9, 10, 11, 12]))
    Swag.require(recorded.timing.state == .Unsupported and recorded.timing.timestampWrites == 0)
    Swag.require(recorded.submissions == 1 and recorded.waits == 1 and recorded.copies == 1 and device.clock == clock)
}

private func liveTimingPools(device: *VulkanDevice)->u64
{
    var count: u64
    for pool in device.queryPools where pool.pool != cast(VkQueryPool, 0)
    {
        count += 1
    }
    return count
}

internal func verifyComputeTimingDevice(device: *VulkanDevice) fail
{
    let gpu: IDevice = device
    let clock = assume cast(IComputeTimestampClock, gpu)
    let supported = clock.supportsGraphicsTimestamps()
    let expected = supported ? ComputeTimingState.Measured : .Unsupported
    let writes = supported ? 2_u32 : 0_u32
    let input = [1_u32, 2, 3, 4, 5]
    var output: [5] u32
    var trace: ComputeDispatchTrace
    var context: ComputeContext
    let baseline = liveTimingPools(device)
    let querySlots = device.queryPools.count
    try context.open(gpu, ref trace)
    try context.transformBuffer(timedTransform, input, output, ref bindTiming)
    context.close()
    Swag.require(trace.commands.timing.state == .Disabled and trace.commands.timing.timestampWrites == 0)
    Swag.require(device.queryPools.count == querySlots and liveTimingPools(device) == baseline)

    try context.open(gpu, ref trace, measureGpu: true)
    try context.transformBuffer(timedTransform, input, output, ref bindTiming)
    context.close()
    Swag.require(Slice.equals(output, [8_u32, 9, 10, 11, 12]))
    Swag.require(trace.commands.timing.state == expected and trace.commands.timing.timestampWrites == writes)
    Swag.require(trace.commands.submissions == 1 and trace.commands.waits == 1 and trace.commands.copies == 1)
    Swag.require(trace.commands.kernels.count == 1 and trace.commands.bufferCopies.count == 1)
    Swag.require(liveTimingPools(device) == baseline)

    var recorded: ComputeCommandTrace
    var batch: ResidentCompute
    try batch.open(gpu, trace: ref recorded, measureGpu: true)
    defer expect batch.close()
    let source = try batch.upload(input)
    let target = try batch.createBuffer!{u32}(input.count)
    let outputBuffer = batch.buffers[1].handle

    try batch.transform(timedResident, source, target)
    let failed = output
    requireError(try batch.observeBuffer(outputBuffer, #sizeof(#type [5] u32), Slice.asMutableBytes(output[until 1])), Errors.BadParameterError)
    Swag.require(Slice.equals(output, failed) and not batch.timer.pool.isValid() and not batch.ticket.isValid())
    Swag.require(liveTimingPools(device) == baseline)
    Swag.require(recorded.stage == .Submission and recorded.submissions == 0 and recorded.waits == 0)
    Swag.require(recorded.timing.state == (supported ? .Unsubmitted : .Unsupported) and recorded.timing.timestampWrites == writes)
    let rejected = recorded

    try batch.transform(timedResident, source, target)
    let ticket = try batch.submit()
    let pool = batch.timer.pool
    Swag.require(ticket.isValid() and pool.isValid() == supported)
    Swag.require(liveTimingPools(device) == baseline + (supported ? 1_u64 : 0_u64))
    Swag.require(recorded.submissions == 1 and recorded.waits == 0 and recorded.timing.timestampWrites == writes)
    Swag.require(recorded.timing.state == (supported ? .Pending : .Unsupported))
    batch.clear()
    Swag.require(batch.timer.pool == pool and batch.ticket.isValid() and recorded.waits == 0)
    try batch.wait()
    Swag.require(not batch.timer.pool.isValid() and recorded.waits == 1 and recorded.timing.state == expected)
    Swag.require(liveTimingPools(device) == baseline)
    if supported
    {
        requireError(try device.queryPool(pool), Errors.BadParameterError)
    }
    try batch.wait()
    Swag.require(recorded.waits == 1 and recorded.timing.state == expected)
    let completed = recorded

    try batch.observe(target, output)
    Swag.require(Slice.equals(output, [8_u32, 9, 10, 11, 12]))
    Swag.require(recorded.copies == 1 and recorded.dispatches == 0 and recorded.waits == 1 and recorded.timing.state == expected)

    if supported
    {
        try batch.transform(timedResident, source, target)
        discard try batch.submit()
        // Deny the diagnostic query read without changing the submitted shader commands.
        let unavailable = try device.queryPool(batch.timer.pool)
        unavailable.count = 1
        try batch.wait()
        Swag.require(recorded.stage == .Complete and recorded.timing.state == .Unavailable)
        Swag.require(recorded.timing.timestampWrites == 2 and recorded.timing.elapsedNs == 0 and liveTimingPools(device) == baseline)
        try batch.observe(target, output)
        Swag.require(Slice.equals(output, [8_u32, 9, 10, 11, 12]) and recorded.timing.state == .Measured)
    }

    try batch.transform(timedResident, source, target)
    let closing = try batch.submit()
    try batch.close()
    Swag.require(gpu.isComplete(closing) and recorded.timing.state == expected and recorded.waits == 1)
    Swag.require(liveTimingPools(device) == baseline)
    Swag.require(completed.timing.state == expected and completed.copies == 0)
    Swag.require(rejected.timing.state == (supported ? .Unsubmitted : .Unsupported) and rejected.submissions == 0)
}
