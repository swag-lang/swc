#global private
#global #[Swag.StrictSafety]

using Core

struct FillPush
{
    values:      Canvas.Elements!{u32}
    add:         u32
}

#[Swag.Shader.Compute]
func addToFirst(push: FillPush)
{
    push.values[0] += push.add
}

// The state before a dynamic fallback must be restored, even when tracked passes left a write active.
#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    var withoutMetadata = deref Swag.Shader.of(addToFirst)
    withoutMetadata.hasResourceInfo = false

    var canvas: Canvas.Context
    expect canvas.open(gpu)
    defer canvas.close()
    let target = expect gpu.createTarget({width: 1, height: 1, format: .Rgba8})
    defer gpu.destroyTarget(target)
    let used   = expect canvas.createBuffer!{u32}(1, [1])
    let unused = expect canvas.createBuffer!{u32}(1, [99])
    expect canvas.begin(target, {})
    expect canvas.dispatch(addToFirst, FillPush{used.elements, 2}, 1)
    expect canvas.dispatchCode(ref withoutMetadata, FillPush{used.elements, 4}, 1)
    expect canvas.dispatch(addToFirst, FillPush{used.elements, 8}, 1)
    let list = canvas.finish()

    var state = ResourceState.AnyRead
    var knownWrites = 0
    var otherWrites = 0
    for command in list.commands where command.kind == .Barrier
    {
        for barrier in list.barriersOf(deref command) where barrier.resource == .Buffer
        {
            if barrier.buffer == used.buffer
            {
                Swag.require(barrier.before == state)
                state = barrier.after
                if state == .ShaderWrite { knownWrites += 1 }
            }
            else if barrier.buffer == unused.buffer and barrier.after == .ShaderWrite
            {
                otherWrites += 1
            }
        }
    }

    Swag.require(state == .AnyRead and knownWrites == 3 and otherWrites == 1)

    let readback = expect gpu.createBuffer({size: 4, usage: .CopyDest, memory: .Readback}, [])
    defer gpu.destroyBuffer(readback)
    var copy: CommandList
    copy.barrier(Barrier.ofBuffer(used.buffer, .AnyRead, .CopySource))
    copy.copyBuffer(used.buffer, 0, readback, 0, 4)
    expect gpu.wait(expect gpu.submit({lists: [list, ref copy]}))
    expect gpu.invalidateBuffer(readback, 0, 4)
    let result = expect gpu.mapBuffer(readback)
    Swag.require(Slice.loadAt!{u32}(result) == 15)
}


// A previously allocated buffer can be bound to the same typed view as a canvas-owned buffer.
#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    let buffer = expect gpu.createBuffer({size: 4, usage: .Storage}, [])
    defer gpu.destroyBuffer(buffer)
    let descriptor = expect gpu.createBufferDescriptor(buffer, 0, 4)
    defer gpu.destroyDescriptor(descriptor)

    let writable = expect Canvas.Elements!{u32}.fromDescriptor(descriptor)
    let readonlyView = expect Canvas.ConstElements!{u32}.fromDescriptor(descriptor)
    Swag.require(writable.index == descriptor.index and readonlyView.index == descriptor.index)
    requireError(try Canvas.Elements!{u32}.fromDescriptor({kind: .Texture, index: 1}))
    requireError(try Canvas.ConstElements!{u32}.fromDescriptor({kind: .Buffer}))
}
