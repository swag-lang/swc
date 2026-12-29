#global private
#global #[Swag.StrictSafety]

using Core

// The storage table rejects invalid ranges before assigning an index, including whole ranges.
#test
{
    const Limit = 16_u64
    let device = expect CpuDevice.open({})
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    Diagnostics.setStorageBufferLimit(device, Limit)
    let buffer = expect gpu.createBuffer(BufferDesc{size: 32, usage: .Storage, memory: .Upload}, [])
    defer gpu.destroyBuffer(buffer)

    requireError(try gpu.createBufferDescriptor(buffer, 15, 0), Errors.BadParameterError)
    requireError(try gpu.createBufferDescriptor(buffer, 0, Limit + 1), Errors.BadParameterError)
    requireError(try gpu.createBufferDescriptor(buffer, 32, 0), Errors.BadParameterError)
    requireError(try gpu.createBufferDescriptor(buffer, 16, Swag.U64.Max), Errors.BadParameterError)

    let smaller = expect gpu.createBufferDescriptor(buffer, 16, Limit - 1)
    defer gpu.destroyDescriptor(smaller)
    let exact = expect gpu.createBufferDescriptor(buffer, 16, Limit)
    defer gpu.destroyDescriptor(exact)
    let tail = expect gpu.createBufferDescriptor(buffer, 16, 0)
    defer gpu.destroyDescriptor(tail)
    Swag.require(smaller.index == 1 and exact.index == 2 and tail.index == 3)

    let bytes = expect gpu.mapBuffer(buffer)
    bytes[31] = 123
    Swag.require(device.entryBuffer(smaller.index).count == Limit - 1)
    let exactBytes = device.entryBuffer(exact.index)
    let tailBytes  = device.entryBuffer(tail.index)
    Swag.require(exactBytes.count == Limit and exactBytes[Limit - 1] == 123)
    Swag.require(tailBytes.count == Limit and tailBytes[Limit - 1] == 123)
}
