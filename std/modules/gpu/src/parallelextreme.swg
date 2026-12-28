#global internal

using Core

private const ParallelExtremeGroup = 64_u32
private groupshared var ParallelExtremeParts: [ParallelExtremeGroup] u32

private struct ParallelExtremePush
{
    source:   Canvas.ConstElements!{u32}
    partials: Canvas.Elements!{u32}
    count:    u32
}

private func selectExtreme!{IsMax: bool}(left, right: u32)->u32
{
    #static if IsMax { return Swag.max(left, right) }
    else { return Swag.min(left, right) }
}

#[Swag.Shader.Compute(ParallelExtremeGroup)]
private func parallelExtremeShader!{IsMax: bool}(push: ParallelExtremePush)
{
    let index = Swag.Shader.globalInvocationId().x
    let lane  = Swag.Shader.localInvocationId().x
    var value = IsMax ? 0_u32 : Swag.U32.Max
    if index < push.count
    {
        value = push.source[index]
    }

    ParallelExtremeParts[lane] = value
    Swag.Shader.workgroupBarrier()

    var offset = ParallelExtremeGroup / 2
    while offset != 0
    {
        if lane < offset
        {
            ParallelExtremeParts[lane] = selectExtreme!{IsMax}(ParallelExtremeParts[lane], ParallelExtremeParts[lane + offset])
        }

        Swag.Shader.workgroupBarrier()
        offset /= 2
    }

    if lane == 0
    {
        push.partials[Swag.Shader.workgroupId().x] = ParallelExtremeParts[0]
    }
}

// Combines one small partial per group, without copying the input back.
private func reduceExtreme!{IsMax: bool}(device: IDevice, source: [..] const u32)->u32 fail
    where waits
{
    var result = IsMax ? 0_u32 : Swag.U32.Max
    if source.count == 0
    {
        return result
    }

    if source.count > Swag.U32.Max
    {
        fail Errors.BadParameterError{"The parallel reduction exceeds a 32-bit invocation extent"}
    }

    let count    = cast(u32, source.count)
    let features = device.features()
    let shader   = Swag.Shader.of(parallelExtremeShader!{IsMax})
    let groups   = try checkComputeDispatch(features, shader, #sizeof(ParallelExtremePush), [count, 1, 1])
    discard try computeStorageSize(features, count, #sizeof(u32))
    discard try computeStorageSize(features, groups[0], #sizeof(u32))

    let bind = func|count|(input: Canvas.ConstElements!{u32}, output: Canvas.Elements!{u32})->ParallelExtremePush
    {
        return {input, output, count}
    }

    var partials: Array!{u32}
    partials.resize(groups[0])
    var compute: ComputeContext
    try compute.open(device)
    defer compute.close()
    try compute.dispatchTransform(shader, source, partials.toSlice(), bind, count)
    for partial in partials
    {
        result = selectExtreme!{IsMax}(result, partial)
    }
    return result
}

func parallelExtremeOn(device: IDevice, source: [..] const u32, isMax: bool)->u32 fail
    where waits
{
    if isMax
    {
        return try reduceExtreme!{true}(device, source)
    }
    return try reduceExtreme!{false}(device, source)
}

func parallelExtremeHardware(source: [..] const u32, isMax: bool)->u32 fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true})
    defer VulkanDevice.close(device)
    return try parallelExtremeOn(device, source, isMax)
}

#premain
{
    Swag.registerParallelExtremeProvider(ref parallelExtremeHardware)
}
