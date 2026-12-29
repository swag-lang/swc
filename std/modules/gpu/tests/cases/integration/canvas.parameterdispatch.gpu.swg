#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private
#global #[Swag.StrictSafety]

using Core

private func discardCanvasParameters(native: *VulkanDevice) fail
{
    let device: IDevice = native
    var canvas: Canvas.Context
    try canvas.open(device)
    defer canvas.close()
    let target = try device.createTarget({width: 1, height: 1, format: .Rgba8})
    defer device.destroyTarget(target)
    let values = try canvas.createBuffer!{u32}(5)
    let push = LargeInPlace{values.elements, largeParameterValues(), 5}

    // Flush unrelated initialization before testing discarded lists, which must not add
    // implicit uploads or consume additional bindless slots.
    var empty: CommandList
    try device.wait(try device.submit({lists: [ref empty]}))
    let submitted = native.queues[0].submitted
    let table = cast(u32, DescriptorKind.Buffer)
    let next = native.tableNext[table]
    let limit = native.tableSizes[table]
    native.tableSizes[table] = next + 1
    defer native.tableSizes[table] = limit
    var seen: Array!{Descriptor}
    var recycled: bool
    for _ in 16
    {
        try canvas.begin(target, {})
        try canvas.dispatch(addLargeParameters, push)
        discard canvas.finish()
        Swag.require(canvas.parameterBuffers.count == 1)
        let storage = canvas.parameterBuffers[0]
        let payload = try device.mapBuffer(storage.handle)
        Swag.require(payload.count == #sizeof(LargeInPlace))
        for previous in seen where previous.index == storage.descriptor.index
        {
            Swag.require(deref previous != storage.descriptor)
            recycled = true
        }
        seen.add(storage.descriptor)
    }
    Swag.require(recycled and native.queues[0].submitted == submitted and native.tableNext[table] <= next + 1)
}

func verifyVulkanCanvasParameters(hardware: bool) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: hardware, validation: true, shaderFallbacks: false})
    defer VulkanDevice.close(device)
    try verifyCanvasParameterDispatch(device)
    try discardCanvasParameters(device)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanCanvasParameters(false)
}

#[Swag.TestTag("integration.compute.parallel.hardware")]
#test
{
    expect verifyVulkanCanvasParameters(true)
}
