#global private

using Core

// The CPU backend does not alias foreign resources or wrap a reused slot onto an old handle.
#test
{
    let device = expect CpuDevice.open()
    defer CpuDevice.close(device)
    let other = expect CpuDevice.open()
    defer CpuDevice.close(other)
    let gpu: IDevice = device
    let foreign: IDevice = other

    let desc = BufferDesc{size: 4, usage: .Storage | .CopySource}
    let original = expect gpu.createBuffer(desc, [])
    let alien = expect foreign.createBuffer(desc, [])
    let texture = expect gpu.createTexture({width: 4, height: 4}, [])
    let destination = expect gpu.createBuffer({size: 4, usage: .CopyDest, memory: .Readback}, [])
    var pending: CommandList
    pending.copyBuffer(original, 0, destination, 0, 4)
    let lists: [1] *const CommandList = [ref pending]

    var current = original
    for _ in 4096
    {
        gpu.destroyBuffer(current)
        current = expect gpu.createBuffer(desc, [])
    }

    Swag.require(resourceSlot(current.id) == resourceSlot(original.id) and current.id != original.id)
    requireError(try gpu.createBufferDescriptor(alien, 0, 0), Errors.BadParameterError)
    requireError(try gpu.createBufferDescriptor({texture.id}, 0, 0), Errors.BadParameterError)
    requireError(try gpu.submit({lists: lists}), Errors.BadParameterError)
    gpu.destroyBuffer(alien)
    gpu.destroyBuffer(original)
    Swag.require((expect gpu.createBufferDescriptor(current, 0, 0)).isValid())
    Swag.require((expect foreign.createBufferDescriptor(alien, 0, 0)).isValid())
}
