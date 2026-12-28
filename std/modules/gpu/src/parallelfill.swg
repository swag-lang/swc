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

func parallelKernelHardware(kernel: *const Swag.Shader.Code, values: [..] u32, first: u32) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true})
    defer VulkanDevice.close(device)
    try parallelKernelOn(device, kernel, values, first)
}

private struct ParallelTransformPush
{
    values: Canvas.Elements!{u32}
    count:  u32
    first:  u32
    source: Canvas.ConstElements!{u32}
}

private struct ParallelTransformScalarPush
{
    values: Canvas.Elements!{u32}
    count:  u32
    first:  u32
    source: Canvas.ConstElements!{u32}
    scalar: u32
}

func parallelTransformOn(device: IDevice, kernel: *const Swag.Shader.Code, values: [..] u32,
                         source: [..] const u32, first: u32, scalar: u32 = 0) fail
    where waits
{
    let count = cast(u32, values.count)
    var compute: ComputeContext
    try compute.open(device)
    defer compute.close()
    if kernel.constantSize == #sizeof(ParallelTransformPush)
    {
        let bind = func|count, first|(source: Canvas.ConstElements!{u32}, target: Canvas.Elements!{u32})->ParallelTransformPush
        {
            return {target, count, first, source}
        }

        try compute.dispatchTransform(kernel, source, values, bind, count)
        return
    }

    let bind = func|count, first, scalar|(source: Canvas.ConstElements!{u32}, target: Canvas.Elements!{u32})->ParallelTransformScalarPush
    {
        return {target, count, first, source, scalar}
    }

    try compute.dispatchTransform(kernel, source, values, bind, count)
}

func parallelTransformHardware(kernel: *const Swag.Shader.Code, values: [..] u32, source: [..] const u32, first, scalar: u32) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true})
    defer VulkanDevice.close(device)
    try parallelTransformOn(device, kernel, values, source, first, scalar)
}

private struct ParallelGridPush
{
    values: Canvas.Elements!{u32}
    width:  u32
    height: u32
}

func parallelGridOn(device: IDevice, kernel: *const Swag.Shader.Code, values: [..] u32, width, height: u32) fail
    where waits
{
    let bind = func|width, height|(target: Canvas.Elements!{u32})->ParallelGridPush => {target, width, height}
    var compute: ComputeContext
    try compute.open(device)
    defer compute.close()
    try compute.dispatchBuffer(kernel, values, bind, width, height)
}

func parallelGridHardware(kernel: *const Swag.Shader.Code, values: [..] u32, width, height: u32) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true})
    defer VulkanDevice.close(device)
    try parallelGridOn(device, kernel, values, width, height)
}

#premain
{
    Swag.registerParallelFillProvider(ref parallelFillHardware)
    Swag.registerParallelKernelProvider(ref parallelKernelHardware)
    Swag.registerParallelTransformProvider(ref parallelTransformHardware)
    Swag.registerParallelGridProvider(ref parallelGridHardware)
}
