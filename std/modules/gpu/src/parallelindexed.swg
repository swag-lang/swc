#global internal

using Core

private struct IndexedPush
{
    source:   Canvas.ConstElements!{u32}
    indices:  Canvas.ConstElements!{u32}
    pending:  Canvas.Elements!{u32}
    visited:  Canvas.Elements!{u32}
    faults:   Canvas.Elements!{u32}
    count:    u32
    bound:    u32
}

#[Swag.Shader.Compute(64)]
private func processIndices!{Scatter: bool}(push: IndexedPush)
{
    let slot = Swag.Shader.globalInvocationId().x
    if slot >= push.count
    {
        return
    }

    let index = push.indices[slot]
    if index >= push.bound
    {
        discard Swag.Shader.atomicOr(ref push.faults[0], cast(u32, Slice.IndexedFault.Bounds))
        return
    }

    #static if Scatter
    {
        let bit = 1_u32 << (index & 31)
        let previous = Swag.Shader.atomicOr(ref push.visited[index >> 5], bit)
        if previous & bit != 0
        {
            discard Swag.Shader.atomicOr(ref push.faults[0], cast(u32, Slice.IndexedFault.Duplicate))
            return
        }
        push.pending[index] = push.source[slot]
    }
    else
    {
        push.pending[slot] = push.source[index]
    }
}

// Both operations submit a private output and a fault word together.
func parallelIndexedOn(device: IDevice, operation: Slice.IndexedOperation, source, indices: [..] const u32, output: [..] u32,
                       trace: maybe *Slice.CollectiveTrace = null) fail
    where waits
{
    let scatter = operation == .Scatter
    let expected = scatter ? source.count : output.count
    if indices.count != expected or source.count > Swag.U32.Max or output.count > Swag.U32.Max
    {
        fail Errors.BadParameterError{"The indexed operation lengths exceed the device extent or differ"}
    }
    if indices.count == 0
    {
        return
    }
    let bound = scatter ? output.count : source.count
    if bound == 0
    {
        try Slice.checkIndexedFault(operation, .Bounds)
    }

    let count    = cast(u32, indices.count)
    let features = device.features()
    let program  = scatter ? Swag.Shader.of(processIndices!{true}) : Swag.Shader.of(processIndices!{false})
    discard try checkComputeDispatch(features, program, #sizeof(IndexedPush), [count, 1, 1])
    let sourceBytes = try computeStorageSize(features, source.count, #sizeof(u32))
    let indexBytes  = try computeStorageSize(features, indices.count, #sizeof(u32))
    let outputBytes = try computeStorageSize(features, output.count, #sizeof(u32))
    let resultBytes = outputBytes + #sizeof(u32)
    let visitBytes  = scatter ? try computeStorageSize(features, (output.count + 31) / 32, #sizeof(u32)) : 0_u64

    var compute: ComputeContext
    try compute.open(device)
    defer compute.close()
    let input = try createCollectiveBuffer(device, sourceBytes, .Storage, Slice.asBytes(source))
    defer input.release(device)
    let addresses = try createCollectiveBuffer(device, indexBytes, .Storage, Slice.asBytes(indices))
    defer addresses.release(device)
    let initial = scatter ? Slice.asBytes(output) : []
    let pending = try createCollectiveBuffer(device, outputBytes, .Storage | .CopySource, initial)
    defer pending.release(device)
    let flags = try createCollectiveBuffer(device, #sizeof(u32), .Storage | .CopySource)
    defer flags.release(device)
    let readback = try device.createBuffer({size: resultBytes, usage: .CopyDest, memory: .Readback}, [])
    defer device.destroyBuffer(readback)

    var push = IndexedPush{source: try Canvas.ConstElements!{u32}.fromDescriptor(input.descriptor),
                           indices: try Canvas.ConstElements!{u32}.fromDescriptor(addresses.descriptor),
                           pending: try Canvas.Elements!{u32}.fromDescriptor(pending.descriptor),
                           faults: try Canvas.Elements!{u32}.fromDescriptor(flags.descriptor),
                           count: count, bound: cast(u32, bound)}
    var visited: CollectiveBuffer
    defer if visited.handle.isValid() { visited.release(device) }
    if scatter
    {
        visited = try createCollectiveBuffer(device, visitBytes, .Storage)
        push.visited = try Canvas.Elements!{u32}.fromDescriptor(visited.descriptor)
    }

    var tracker: ComputeResourceTracker
    var commands: CommandList
    tracker.transition(ref commands, [ComputeAccess.read(input.handle), ComputeAccess.read(addresses.handle),
                                      ComputeAccess.write(pending.handle), ComputeAccess.write(flags.handle),
                                      ComputeAccess.write(visited.handle)])
    try compute.dispatchCode(ref commands, program, push, count)
    tracker.restore(ref commands)

    commands.barrier(Barrier.ofBuffer(pending.handle, .AnyRead, .CopySource))
    commands.barrier(Barrier.ofBuffer(flags.handle, .AnyRead, .CopySource))
    commands.copyBuffer(pending.handle, 0, readback, 0, outputBytes)
    commands.copyBuffer(flags.handle, 0, readback, outputBytes, #sizeof(u32))
    try device.wait(try device.submit({lists: [ref commands]}))
    try device.invalidateBuffer(readback, 0, resultBytes)
    let returned = try device.mapBuffer(readback)
    if returned.count < resultBytes
    {
        fail Errors.InvalidFormatError{"The indexed readback is incomplete"}
    }

    let faults = cast(Slice.IndexedFault, Slice.loadAt!{u32}(returned, outputBytes))
    try Slice.checkIndexedFault(operation, faults)
    Slice.copy(Slice.asMutableBytes(output), returned[until outputBytes])
    captureCollectiveTrace(trace, ref commands, features.name, sourceBytes + indexBytes + initial.count, resultBytes)
}

private func indexedHardware(operation: Slice.IndexedOperation, source, indices: [..] const u32,
                             output: [..] u32, trace: maybe *Slice.CollectiveTrace) fail
{
    let device = try VulkanDevice.open({requireHardwareCompute: true})
    defer VulkanDevice.close(device)
    try parallelIndexedOn(device, operation, source, indices, output, trace)
}

#premain
{
    Slice.registerIndexedProvider(ref indexedHardware)
}
