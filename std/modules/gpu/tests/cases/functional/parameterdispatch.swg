#global private
#global #[Swag.StrictSafety]

using Core

#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    checkLargeParameterDispatch(device)
}

#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    let table = cast(u32, DescriptorKind.Buffer)
    let before = gpu.memoryStatus().heaps[0].usage
    device.tableSizes[table] = 2
    var trace: ComputeDispatchTrace
    var context: ComputeContext
    expect context.open(gpu, ref trace)
    defer context.close()

    let bind = func||(target: Canvas.Elements!{u32})->LargeInPlace => {target, largeParameterValues(), 3}
    var values = [5_u32, 9, 14]
    requireError(try context.dispatchToBuffer(addLargeParameters, values, bind), Swag.SystemError)
    Swag.require(trace.stage == .Allocation and trace.stats.submissions == 0 and trace.parameterBytes == 0)
    Swag.require(Slice.equals(values, [5_u32, 9, 14]))
    Swag.require(gpu.memoryStatus().heaps[0].usage == before and device.tableFree[table].count == 1)
}
