#global internal

using Core

private struct ParallelFillPush
{
    values: Canvas.Elements!{u32}
    count:  u32
    first:  u32
    base:   u32
    factor: u32
}

#[Swag.Shader.Compute(64)]
private func parallelFillShader(push: ParallelFillPush)
{
    let index = Swag.Shader.globalInvocationId().x
    if index < push.count
    {
        push.values[index] = push.base + push.factor * (push.first + index)
    }
}

// The runtime has already checked bounds and integer arithmetic. Copy back only after completion.
func parallelFillOn(device: IDevice, values: [..] u32, first, base, factor: u32) fail
    where waits
{
    let count = cast(u32, values.count)
    let bind = func|count, first, base, factor|(target: Canvas.Elements!{u32})->ParallelFillPush
    {
        return {target, count, first, base, factor}
    }

    var compute: ComputeContext
    try compute.open(device)
    defer compute.close()
    try compute.dispatchToBuffer(parallelFillShader, values, bind, count)
}

private func parallelFillHardware(values: [..] u32, first, base, factor: u32) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true})
    defer VulkanDevice.close(device)
    try parallelFillOn(device, values, first, base, factor)
}

private struct ParallelKernelPush
{
    values: Canvas.Elements!{u32}
    count:  u32
    first:  u32
}

func parallelKernelOn(device: IDevice, kernel: *const Swag.Shader.Code, values: [..] u32, first: u32) fail
    where waits
{
    let count = cast(u32, values.count)
    let bind = func|count, first|(target: Canvas.Elements!{u32})->ParallelKernelPush => {target, count, first}

    var compute: ComputeContext
    try compute.open(device)
    defer compute.close()
    try compute.dispatchBuffer(kernel, values, bind, count)
}

private func parallelKernelHardware(kernel: *const Swag.Shader.Code, values: [..] u32, first: u32) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true})
    defer VulkanDevice.close(device)
    try parallelKernelOn(device, kernel, values, first)
}

#premain
{
    Swag.registerParallelFillProvider(ref parallelFillHardware)
    Swag.registerParallelKernelProvider(ref parallelKernelHardware)
}
