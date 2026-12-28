#global private

using Core

struct FillPush
{
    descriptor: u32
    count:      u32
}

#[Swag.Shader.Compute(4)]
func fill(push: FillPush)
{
    let index = Swag.Shader.globalInvocationId().x
    if index < push.count
    {
        Swag.Shader.buffer!{u32}(0, 2, push.descriptor)[index] = 100 + 3 * index
    }
}

#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    var context: ComputeContext
    expect context.open(gpu)
    defer context.close()

    const Count = 13_u32
    const Bytes = cast(u64, Count) * #sizeof(u32)
    let buffer  = expect gpu.createBuffer({size: Bytes, usage: .Storage | .CopySource}, [])
    defer gpu.destroyBuffer(buffer)
    requireError(try gpu.createBufferDescriptor(buffer, 4, Swag.U64.Max))
    let entry = expect gpu.createBufferDescriptor(buffer, 0, Bytes)
    defer gpu.destroyDescriptor(entry)
    let readback = expect gpu.createBuffer({size: Bytes, usage: .CopyDest, memory: .Readback}, [])
    defer gpu.destroyBuffer(readback)

    let shader = Swag.shaderOf(fill)
    let push   = FillPush{entry.index, Count}
    var commands: CommandList
    expect context.dispatch(ref commands, fill, push, 0)
    requireError(try context.dispatchCode(ref commands, shader, Count, Count))
    let tooWide = gpu.features().maxDispatchGroups[0] * shader.workgroup[0] + 1
    requireError(try context.dispatchCode(ref commands, shader, push, tooWide))
    Swag.require(commands.isEmpty())

    commands.barrier(Barrier.ofBuffer(buffer, .AnyRead, .ShaderWrite))
    expect context.dispatch(ref commands, fill, push, Count)
    commands.barrier(Barrier.ofBuffer(buffer, .ShaderWrite, .ShaderWrite))
    expect context.dispatchCode(ref commands, shader, push, Count)
    commands.barrier(Barrier.ofBuffer(buffer, .ShaderWrite, .CopySource))
    commands.copyBuffer(buffer, 0, readback, 0, Bytes)

    var bound: PipelineHandle
    var dispatches = 0
    for command in commands.commands
    {
        switch command.kind
        {
        case .SetPipeline:
            if bound.isValid()
            {
                Swag.require(bound == command.pipeline)
            }
            bound = command.pipeline
        case .Dispatch:
            Swag.require(command.groups[0] == 4)
            dispatches += 1
        default:
            break
        }
    }

    Swag.require(bound.isValid() and dispatches == 2)
    var invalid: CommandList
    invalid.dispatch(gpu.features().maxDispatchGroups[0] + 1)
    requireError(try gpu.submit({lists: [ref commands, ref invalid]}))
    Swag.require(device.stats().submissions == 0)
    invalid.clear()
    expect gpu.wait(expect gpu.submit({lists: [ref commands, ref invalid]}))
    expect gpu.invalidateBuffer(readback, 0, Bytes)
    let values = expect gpu.mapBuffer(readback)
    for index in Count
    {
        Swag.require(Slice.loadAt!{u32}(values, cast(u64, index) * 4) == 100 + 3 * index)
    }
}

struct AddPush
{
    values: Canvas.Elements!{u32}
    count:  u32
}

#[Swag.Shader.Compute(4)]
func add(push: AddPush)
{
    let index = Swag.Shader.globalInvocationId().x
    if index < push.count
    {
        push.values[index] += 10
    }
}

#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    var context: ComputeContext
    expect context.open(device)
    defer context.close()

    var values: [3] u32 = [5, 6, 7]
    let bind = func||(buffer: Canvas.Elements!{u32})->AddPush => {buffer, 3}
    expect context.dispatchToBuffer(add, values, bind, 3)
    Swag.require(values[0] == 15 and values[1] == 16 and values[2] == 17)

    let bytes  = Slice.asMutableBytes(values)
    let shader = Swag.shaderOf(add, AddPush)
    requireError(try context.dispatchBufferBytes(shader, bytes[until 11], bind, 3))
    Swag.require(values[0] == 15 and values[1] == 16 and values[2] == 17)
    let tooWide = cast(IDevice, device).features().maxDispatchGroups[0] * shader.workgroup[0] + 1
    requireError(try context.dispatchBufferBytes(shader, bytes, bind, tooWide))
    Swag.require(values[0] == 15 and values[1] == 16 and values[2] == 17)
    expect context.dispatchBufferBytes(shader, bytes, bind, 3)
    Swag.require(values[0] == 25 and values[1] == 26 and values[2] == 27)

    let stats = context.stats()
    Swag.require(stats.recordedDispatches == 2 and stats.pipelinesCreated == 1 and stats.pipelineReuses == 1)
    Swag.require(stats.uploadBytes == 24 and stats.readbackBytes == 24)
    Swag.require(stats.submissions == 2 and stats.waits == 2)
}


// Round workgroups and check byte ranges without overflowing intermediates.
#test
{
    var shader = deref Swag.Shader.of(fill)
    shader.workgroup = [7, 1, 1]
    let features = DeviceFeatures{maxDispatchGroups: [Swag.U32.Max, Swag.U32.Max, Swag.U32.Max],
                                  maxPushConstantBytes: 128, storageBuffers: true, maxStorageBufferBytes: 8}
    let groups = expect checkComputeDispatch(features, ref shader, #sizeof(FillPush), [Swag.U32.Max - 3, 1, 1])
    Swag.require(groups[0] == (Swag.U32.Max - 3) / 7)
    requireError(try checkComputeDispatch(features, ref shader, #sizeof(FillPush), [Swag.U32.Max, 1, 1]))

    let size = expect computeStorageSize(features, 2, 4)
    Swag.require(size == 8)
    requireError(try computeStorageSize(features, Swag.U64.Max, 4))
    requireError(try storageDescriptorRange(16, 8, 0, 7))
    let remaining = expect storageDescriptorRange(16, 8, 0, 8)
    Swag.require(remaining == 8)
}
