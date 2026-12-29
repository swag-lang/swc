#global private
#global #[Swag.StrictSafety]

using Core

private struct ResidentStep
{
    source: Canvas.ConstElements!{u32}
    target: Canvas.Elements!{u32}
    amount: u32
    count:  u32
}

#[Swag.Shader.Compute(8)]
private func residentStep(push: ResidentStep)
{
    let index = Swag.Shader.globalInvocationId().x
    if index < push.count
    {
        push.target[index] = push.source[index] + push.amount
    }
}

internal func verifyResidentComputeDevice(device: IDevice) fail
{
    let inputs: [11] u32 = [5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]
    let width = cast(u32, inputs.count)
    let bytes = Slice.asBytes(inputs)
    let left = try createCollectiveBuffer(device, bytes.count, .Storage | .CopySource, bytes)
    defer left.release(device)
    let right = try createCollectiveBuffer(device, bytes.count, .Storage | .CopySource)
    defer right.release(device)

    let fromLeft  = try Canvas.ConstElements!{u32}.fromDescriptor(left.descriptor)
    let fromRight = try Canvas.ConstElements!{u32}.fromDescriptor(right.descriptor)
    let intoLeft  = try Canvas.Elements!{u32}.fromDescriptor(left.descriptor)
    let intoRight = try Canvas.Elements!{u32}.fromDescriptor(right.descriptor)
    let leftToRight = [ComputeAccess.read(left.handle), ComputeAccess.write(right.handle)]
    let rightToLeft = [ComputeAccess.read(right.handle), ComputeAccess.write(left.handle)]
    let leftToLeft = [ComputeAccess.read(left.handle), ComputeAccess.read(left.handle), ComputeAccess.write(left.handle)]

    let forward = ResidentStep{fromLeft, intoRight, 7, width}
    let reverse = ResidentStep{fromRight, intoLeft, 11, width}
    let update = ResidentStep{fromLeft, intoLeft, 13, width}
    var batch: ResidentCompute
    try batch.open(device, maxPasses: 3, maxAccessesPerPass: 3)
    defer expect batch.close()

    try batch.dispatch(residentStep, forward, leftToRight, 0)
    Swag.require(batch.commands.isEmpty())
    try batch.dispatch(residentStep, forward, leftToRight, width)
    let tooMany = [leftToRight[0], leftToRight[1], leftToRight[0], leftToRight[1]]
    requireError(try batch.dispatch(residentStep, reverse, tooMany, width), Errors.BadParameterError)
    try batch.dispatch(residentStep, reverse, rightToLeft, width)
    try batch.dispatch(residentStep, update, leftToLeft, width)
    requireError(try batch.dispatch(residentStep, forward, leftToRight, width), Errors.BadParameterError)

    var dispatches, barriers: u64
    for command in batch.commands.commands
    {
        switch command.kind
        {
        case .Dispatch: dispatches += 1
        case .Barrier:  barriers += batch.commands.barriersOf(deref command).count
        case .CopyBuffer: Swag.require(false)
        default: break
        }
    }
    Swag.require(dispatches == 3 and barriers == 4)

    var observed: [13] u32
    Slice.fill(observed, 0xDEAD_BEEF)
    try batch.observeBuffer(left.handle, #sizeof(u32), Slice.asMutableBytes(observed[1 until 11]))
    for value, index in observed[1 until 11]
    {
        Swag.require(value == inputs[index + 1] + 31)
    }
    Swag.require(observed[0] == 0xDEAD_BEEF and observed[11] == 0xDEAD_BEEF and observed[12] == 0xDEAD_BEEF)

    // The host can replace a resting buffer after observation and submit new passes.
    try device.writeBuffer(left.handle, 0, bytes)
    try batch.dispatch(residentStep, forward, leftToRight, width)
    let ticket = try batch.submit()
    Swag.require(ticket.isValid() and ticket.queue == .Graphics)
    batch.clear()
    requireError(try batch.dispatch(residentStep, update, leftToLeft, width), Errors.BadParameterError)
    requireError(try batch.observeBuffer(right.handle, 0, Slice.asMutableBytes(observed[until 11])), Errors.BadParameterError)
    try batch.wait()
    Swag.require(device.isComplete(ticket))
    try batch.wait()
    try batch.observeBuffer(right.handle, 0, Slice.asMutableBytes(observed[until 11]))
    for value, index in observed[until 11]
    {
        Swag.require(value == inputs[index] + 7)
    }

    // An incompatible raw layout invalidates the whole unsubmitted recording.
    try batch.dispatch(residentStep, reverse, rightToLeft, width)
    requireError(try batch.dispatchCode(Swag.Shader.of(residentStep), 1_u32, rightToLeft, width), Errors.BadParameterError)
    let empty = try batch.submit()
    Swag.require(not empty.isValid())

    let saved = observed
    requireError(try batch.observeBuffer(right.handle, Swag.U64.Max, Slice.asMutableBytes(observed[until 11])), Errors.BadParameterError)
    requireError(try batch.observeBuffer(right.handle, bytes.count, Slice.asMutableBytes(observed[until 11])), Errors.BadParameterError)
    Swag.require(Slice.equals(observed, saved))

    // Closing also retires a submitted ticket and leaves the borrowed device open.
    try batch.dispatch(residentStep, update, leftToLeft, width)
    let last = try batch.submit()
    try batch.close()
    Swag.require(device.isComplete(last))
    try batch.open(device)
    try batch.observeBuffer(left.handle, 0, Slice.asMutableBytes(observed[until 11]))
    for value, index in observed[until 11]
    {
        Swag.require(value == inputs[index] + 13)
    }
}

#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    let before = gpu.memoryStatus().heaps[0].usage
    expect verifyResidentComputeDevice(device)
    Swag.require(gpu.memoryStatus().heaps[0].usage == before)
    let stats = device.stats()
    Swag.require(stats.submissions == 5 and stats.dispatches == 5 and stats.copies == 3)
}
