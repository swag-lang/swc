#global internal

using Core, Core.Math.Simd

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

// Copies the source once and reads just the typed workgroup partials after one submission.
private func extremePartials!{S, T, P}(device: IDevice, source: [..] const S, shader: *const Swag.ShaderCode,
                                        bind: func||(Canvas.ConstElements!{S}, Canvas.Elements!{T}, u32)->P)->Array!{T} fail
    where waits
{
    if source.count > Swag.U32.Max
    {
        fail Errors.BadParameterError{"The parallel reduction exceeds a 32-bit invocation extent"}
    }

    let count    = cast(u32, source.count)
    let features = device.features()
    let groups   = try checkComputeDispatch(features, shader, #sizeof(P), [count, 1, 1])
    discard try computeStorageSize(features, count, #sizeof(S))
    discard try computeStorageSize(features, groups[0], #sizeof(T))

    let bindCount = func|ref bind, count|(input: Canvas.ConstElements!{S}, output: Canvas.Elements!{T})->P
    {
        return bind(input, output, count)
    }
    var partials: Array!{T}
    partials.resize(groups[0])
    var compute: ComputeContext
    try compute.open(device)
    defer compute.close()
    try compute.dispatchTransform(shader, source, partials.toSlice(), bindCount, count)
    return #move partials
}

private func reduceExtreme!{IsMax: bool}(device: IDevice, source: [..] const u32)->u32 fail
    where waits
{
    var result = IsMax ? 0_u32 : Swag.U32.Max
    if source.count == 0
    {
        return result
    }

    let bind = func||(input: Canvas.ConstElements!{u32}, output: Canvas.Elements!{u32}, count: u32)->ParallelExtremePush
    {
        return {input, output, count}
    }
    let partials = try extremePartials(device, source, Swag.Shader.of(parallelExtremeShader!{IsMax}), bind)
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
