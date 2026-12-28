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

private groupshared var ParallelMinMaxParts: [ParallelExtremeGroup] S32x2

private struct ParallelMinMaxPush
{
    source:   Canvas.ConstElements!{s32}
    partials: Canvas.Elements!{S32x2}
    count:    u32
}

#[Swag.Shader.Compute(ParallelExtremeGroup)]
private func parallelMinMaxShader(push: ParallelMinMaxPush)
{
    let index = Swag.Shader.globalInvocationId().x
    let lane  = Swag.Shader.localInvocationId().x
    var bounds: S32x2 = [Swag.S32.Max, Swag.S32.Min]
    if index < push.count
    {
        let value = push.source[index]
        bounds = [value, value]
    }

    ParallelMinMaxParts[lane] = bounds
    Swag.Shader.workgroupBarrier()
    var offset = ParallelExtremeGroup / 2
    while offset != 0
    {
        if lane < offset
        {
            let left  = ParallelMinMaxParts[lane]
            let right = ParallelMinMaxParts[lane + offset]
            ParallelMinMaxParts[lane] = [Swag.min(left.x, right.x), Swag.max(left.y, right.y)]
        }
        Swag.Shader.workgroupBarrier()
        offset /= 2
    }
    if lane == 0
    {
        push.partials[Swag.Shader.workgroupId().x] = ParallelMinMaxParts[0]
    }
}

// Copies the source once and reads just the typed workgroup partials after one submission.
private func extremePartials!{S, T, P}(device: IDevice, source: [..] const S, shader: *const Swag.ShaderCode,
                                        bind: func||(Canvas.ConstElements!{S}, Canvas.Elements!{T}, u32)->P,
                                        trace: maybe *Slice.CollectiveTrace = null)->Array!{T} fail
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
    var dispatch: ComputeDispatchTrace
    var compute: ComputeContext
    try compute.open(device, trace ? ref dispatch : null)
    defer compute.close()
    try compute.dispatchTransform(shader, source, partials.toSlice(), bindCount, count)
    if let report = trace
    {
        deref report = {placement: .Gpu, deviceName: #move dispatch.device,
                        uploadBytes: dispatch.stats.uploadBytes, readbackBytes: dispatch.stats.readbackBytes,
                        dispatches: dispatch.stats.recordedDispatches, barriers: dispatch.barriers, copies: dispatch.copies,
                        submissions: dispatch.stats.submissions, waits: dispatch.stats.waits}
    }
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

func parallelS32MinMaxOn(device: IDevice, source: [..] const s32, trace: maybe *Slice.CollectiveTrace = null)->Slice.S32Extrema fail
    where waits
{
    if source.count == 0
    {
        fail Errors.BadParameterError{"Cannot get extrema of an empty slice without initial bounds"}
    }

    let bind = func||(input: Canvas.ConstElements!{s32}, output: Canvas.Elements!{S32x2}, count: u32)->ParallelMinMaxPush
    {
        return {input, output, count}
    }
    let partials = try extremePartials(device, source, Swag.Shader.of(parallelMinMaxShader), bind, trace)
    var result = Slice.S32Extrema{Swag.S32.Max, Swag.S32.Min}
    for partial in partials
    {
        result.min = Swag.min(result.min, partial.x)
        result.max = Swag.max(result.max, partial.y)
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

private func parallelS32MinMaxHardware(source: [..] const s32, trace: maybe *Slice.CollectiveTrace)->Slice.S32Extrema fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true})
    defer VulkanDevice.close(device)
    return try parallelS32MinMaxOn(device, source, trace)
}

#premain
{
    Swag.registerParallelExtremeProvider(ref parallelExtremeHardware)
    Slice.registerS32ExtremaProvider(ref parallelS32MinMaxHardware)
}
