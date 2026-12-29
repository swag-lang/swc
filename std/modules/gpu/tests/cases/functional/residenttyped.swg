#global private
#global #[Swag.StrictSafety]

using Core, Core.Math.Simd

#[Swag.Shader.Compute(8)]
private func residentAdd(args: ResidentTransform!{u32, u32})
{
    let index = Swag.Shader.globalInvocationId().x
    if index < args.outputCount
    {
        args.output[index] = index < args.inputCount ? args.input[index] + 7 : 0
    }
}

#[Swag.Shader.Compute(8)]
private func residentDouble(args: ResidentTransform!{u32, u32})
{
    let index = Swag.Shader.globalInvocationId().x
    if index < args.outputCount
    {
        args.output[index] = args.input[index] * 2
    }
}

#[Swag.Shader.Compute(8)]
private func residentOtherBinding(args: ResidentTransform!{u32, u32})
{
    let index = Swag.Shader.globalInvocationId().x
    if index < args.outputCount
    {
        args.output[index] = Swag.Shader.readBuffer!{u32}(0, 2, args.inputCount)[index]
    }
}

#[Swag.Shader.Compute(8)]
private func residentUnknownBinding(args: ResidentTransform!{u32, u32})
{
    let index = Swag.Shader.globalInvocationId().x
    if index < args.outputCount
    {
        args.output[index] = Swag.Shader.readBuffer!{u32}(0, 2, args.inputCount + 1)[index]
    }
}

#[Swag.Shader.Compute(8)]
private func residentPair(args: ResidentTransform!{u32, U32x2})
{
    let index = Swag.Shader.globalInvocationId().x
    if index < args.outputCount
    {
        args.output[index] = [args.input[index], index]
    }
}

internal func verifyResidentTypedDevice(device: IDevice) fail
{
    var values: [13] u32 = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]
    var batch: ResidentCompute
    try batch.open(device, maxBuffers: 3)
    defer expect batch.close()
    let source = try batch.upload(values)
    let target = try batch.createBuffer!{u32}(values.count)
    let pairs  = try batch.createBuffer!{U32x2}(values.count)
    Slice.fill(values, 100)
    requireError(try batch.createBuffer!{u32}(1), Errors.BadParameterError)

    var other: ResidentCompute
    try other.open(device)
    let foreign = try other.createBuffer!{u32}(values.count)
    defer expect other.close()
    requireError(try batch.transform(residentAdd, source, foreign), Errors.BadParameterError)
    requireError(try batch.transform(residentAdd, source, source), Errors.BadParameterError)
    try batch.transform(residentAdd, source, target)
    requireError(try batch.transform(residentOtherBinding, source, target), Errors.BadParameterError,
                 "A resident compute transform uses a resource outside its typed bindings")
    requireError(try batch.transform(residentUnknownBinding, source, target), Errors.BadParameterError,
                 "A resident compute transform needs complete shader resource metadata")
    try batch.transform(residentDouble, target, source)
    try batch.transform(residentPair, source, pairs)

    var dispatches: u64
    for command in batch.commands.commands
    {
        Swag.require(command.kind != .CopyBuffer)
        if command.kind == .Dispatch
        {
            dispatches += 1
        }
    }
    Swag.require(dispatches == 3 and not batch.ticket.isValid())
    Swag.require(batch.buffers.count == 3)

    var result: [15] U32x2
    let sentinel: U32x2 = [999, 999]
    Slice.fill(result, sentinel)
    requireError(try batch.observe(pairs, result), Errors.BadParameterError)
    for value in result
    {
        Swag.require(value.x == sentinel.x and value.y == sentinel.y)
    }
    try batch.observe(pairs, result[1 until 14])
    for value, index in result[1 until 14]
    {
        Swag.require(value.x == 2 * (index + 7) and value.y == index)
    }
    Swag.require(result[0].x == sentinel.x and result[0].y == sentinel.y)
    Swag.require(result[14].x == sentinel.x and result[14].y == sentinel.y)

    // Tokens stay alive through asynchronous execution and cannot escape to the next open.
    try batch.transform(residentAdd, source, target)
    let ticket = try batch.submit()
    Swag.require(ticket.isValid())
    requireError(try batch.upload(values), Errors.BadParameterError)
    requireError(try batch.observe(target, values), Errors.BadParameterError)
    try batch.close()
    Swag.require(device.isComplete(ticket))
    try batch.open(device)
    let replacement = try batch.createBuffer!{u32}(values.count)
    requireError(try batch.transform(residentAdd, source, replacement), Errors.BadParameterError)
    requireError(try batch.observe(source, values), Errors.BadParameterError)
}

#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    let before = gpu.memoryStatus().heaps[0].usage

    var batch: ResidentCompute
    expect batch.open(gpu, maxBuffers: 1)
    defer expect batch.close()
    requireError(try batch.createBuffer!{u32}(0), Errors.BadParameterError)
    requireError(try batch.createBuffer!{u32}(cast(u64, Swag.U32.Max) + 1), Errors.BadParameterError)
    requireError(try batch.createBuffer!{u32}(1, [1, 2]), Errors.BadParameterError)
    let saved = device.tableSizes[cast(u32, DescriptorKind.Buffer)]
    device.tableSizes[cast(u32, DescriptorKind.Buffer)] = 1
    requireError(try batch.upload([1_u32, 2]), Swag.SystemError)
    device.tableSizes[cast(u32, DescriptorKind.Buffer)] = saved
    Swag.require(gpu.memoryStatus().heaps[0].usage == before and batch.buffers.isEmpty())

    expect verifyResidentTypedDevice(device)
    let stats = device.stats()
    Swag.require(stats.submissions == 2 and stats.dispatches == 4 and stats.copies == 1)
    Swag.require(gpu.memoryStatus().heaps[0].usage == before)
}
