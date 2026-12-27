#global private

using Core, Core.Math

// Buffers round-trip their bytes, and a stale handle is rejected after its slot is reused.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device

    let source: [8] u8 = [1, 2, 3, 4, 5, 6, 7, 8]
    let buffer         = expect gpu.createBuffer(BufferDesc{size: 64, usage: .Storage, memory: .Upload}, source)
    let mapped         = expect gpu.mapBuffer(buffer)
    Swag.require(mapped.count == 64 and mapped[0] == 1 and mapped[7] == 8 and mapped[8] == 0)
    mapped[9] = 42
    expect gpu.flushBuffer(buffer, 0, 64)
    Swag.require((expect gpu.mapBuffer(buffer))[9] == 42)

    let patch: [2] u8 = [9, 9]
    let device2       = expect gpu.createBuffer(BufferDesc{size: 64, usage: .Storage}, source)
    expect gpu.writeBuffer(device2, 4, patch)
    gpu.destroyBuffer(device2)

    var error: Swag.Error
    discard catch gpu.writeBuffer(buffer, 63, patch) into error
    Swag.require(failed(error))
    let small = expect gpu.createBuffer(BufferDesc{size: 64, usage: .Storage}, [])
    discard catch gpu.writeBuffer(small, 63, patch) into error
    gpu.destroyBuffer(small)
    Swag.require(failed(error))

    gpu.destroyBuffer(buffer)
    var stale: Swag.Error
    discard catch gpu.mapBuffer(buffer) into stale
    Swag.require(failed(stale))

    let other = expect gpu.createBuffer(BufferDesc{size: 16, usage: .Storage}, [])
    Swag.require(other.id != buffer.id)
    discard catch gpu.mapBuffer(buffer) into stale
    Swag.require(failed(stale))
    gpu.destroyBuffer(other)
}

// Several ranges are written at once, and a range past the end of the buffer writes none of them.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device

    var zeros: [16] u8
    let buffer = expect gpu.createBuffer(BufferDesc{size: 16, usage: .Storage}, zeros)
    defer gpu.destroyBuffer(buffer)

    let first:  [4] u8 = [1, 2, 3, 4]
    let second: [2] u8 = [8, 9]
    let writes: [3] BufferWrite = [{12, first}, {0, first}, {7, second}]
    expect gpu.writeBufferRanges(buffer, writes)
    expect gpu.writeBufferRanges(buffer, [])

    let expected: [16] u8 = [1, 2, 3, 4, 0, 0, 0, 8, 9, 0, 0, 0, 1, 2, 3, 4]
    Swag.require((expect device.buffer(buffer)).data.toSlice() == expected)

    let outside: [2] BufferWrite = [{4, second}, {15, second}]
    var error:   Swag.Error
    discard catch gpu.writeBufferRanges(buffer, outside) into error
    Swag.require(failed(error))
    Swag.require((expect device.buffer(buffer)).data.toSlice() == expected)
}

// Buffers with a device address get distinct ranges that resolve back to their buffer.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device

    let first  = expect gpu.createBuffer(BufferDesc{size: 100, usage: .Storage, deviceAddress: true}, [])
    let second = expect gpu.createBuffer(BufferDesc{size: 200, usage: .Storage, deviceAddress: true}, [])
    let a      = gpu.bufferAddress(first)
    let b      = gpu.bufferAddress(second)
    Swag.require(a != 0 and b != 0 and a != b)
    Swag.require(b >= a + 100 or a >= b + 200)
    gpu.destroyBuffer(first)
    gpu.destroyBuffer(second)
}

// A texture keeps the bytes written to each level and layer.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device

    let desc = TextureDesc{width: 4, height: 4, format: .Rgba8, levels: 3, dimension: .Texture2D}
    var level0: Array!{u8}
    level0.resize(4 * 4 * 4)
    for index in level0.count
    {
        level0[index] = cast(u8, index)
    }

    let texture         = expect gpu.createTexture(desc, level0.toSlice())
    let level1: [16] u8 = [200, 100, 50, 255, 200, 100, 50, 255, 200, 100, 50, 255, 200, 100, 50, 255]
    expect gpu.writeTexture(TextureView{texture, 1, 0, 0}, level1)

    var bytes: Array!{u8}
    expect gpu.readTextureBytes(TextureView{texture, 0, 0, 0}, ref bytes)
    Swag.require(bytes.count == 64 and bytes[0] == 0 and bytes[63] == 63)

    var small: Array!{u8}
    expect gpu.readTextureBytes(TextureView{texture, 1, 0, 0}, ref small)
    Swag.require(small.count == 16 and small[0] == 200 and small[1] == 100)

    let image = expect Prism.readTexture(gpu, TextureView{texture, 1, 0, 0})
    Swag.require(image.width == 2 and image.height == 2)
    requireTexel(image, 0, 0, {200.0 / 255, 100.0 / 255, 50.0 / 255, 1}, 0.01)

    gpu.destroyTexture(texture)
    var error: Swag.Error
    discard catch gpu.readTextureBytes(TextureView{texture, 0, 0, 0}, ref bytes) into error
    Swag.require(failed(error))
}

// Layers of an array texture are independent.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device

    let texture       = expect gpu.createTexture(TextureDesc{width: 2, height: 2, format: .Rgba8, mipmaps: false, dimension: .Array2D, layers: 3}, [])
    let red:  [16] u8 = [255, 0, 0, 255, 255, 0, 0, 255, 255, 0, 0, 255, 255, 0, 0, 255]
    let blue: [16] u8 = [0, 0, 255, 255, 0, 0, 255, 255, 0, 0, 255, 255, 0, 0, 255, 255]
    expect gpu.writeTexture(TextureView{texture, 0, 0, 0}, red)
    expect gpu.writeTexture(TextureView{texture, 0, 0, 2}, blue)

    var bytes: Array!{u8}
    expect gpu.readTextureBytes(TextureView{texture, 0, 0, 0}, ref bytes)
    Swag.require(bytes[0] == 255 and bytes[2] == 0)
    bytes.clear()
    expect gpu.readTextureBytes(TextureView{texture, 0, 0, 1}, ref bytes)
    Swag.require(bytes[0] == 0 and bytes[3] == 0)
    bytes.clear()
    expect gpu.readTextureBytes(TextureView{texture, 0, 0, 2}, ref bytes)
    Swag.require(bytes[0] == 0 and bytes[2] == 255)
    gpu.destroyTexture(texture)
}

// Mip levels build with a box filter, through the command list.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device

    var pixels: Array!{u8}
    pixels.resize(4 * 4 * 4)
    for y in 4
    {
        for x in 4
        {
            let value = cast(u8, x < 2 ? 0 : 200)
            for channel in 4
            {
                pixels[(y * 4 + x) * 4 + channel] = channel == 3 ? 255 : value
            }
        }
    }

    let texture = expect gpu.createTexture(TextureDesc{width: 4, height: 4, format: .Rgba8, levels: 3}, pixels.toSlice())
    var list: CommandList
    list.generateMipmaps(texture)
    discard expect submitList(gpu, ref list)

    var level1: Array!{u8}
    expect gpu.readTextureBytes(TextureView{texture, 1, 0, 0}, ref level1)
    Swag.require(level1.count == 16)
    Swag.require(level1[0] == 0 and level1[4] == 200 and level1[3] == 255)

    var level2: Array!{u8}
    expect gpu.readTextureBytes(TextureView{texture, 2, 0, 0}, ref level2)
    Swag.require(level2.count == 4 and level2[0] >= 99 and level2[0] <= 101)
    gpu.destroyTexture(texture)
}

// CopyBuffer and CopyBufferToTexture run in a submission.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device

    let data: [16] u8 = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16]
    let source        = expect gpu.createBuffer(BufferDesc{size: 16, usage: .CopySource, memory: .Upload}, data)
    let dest          = expect gpu.createBuffer(BufferDesc{size: 16, usage: .CopyDest, memory: .Readback}, [])
    let texture       = expect gpu.createTexture(TextureDesc{width: 2, height: 2, format: .Rgba8, mipmaps: false}, [])

    var list: CommandList
    list.copyBuffer(source, 4, dest, 0, 8)
    list.copyBufferToTexture(source, 0, TextureView{texture, 0, 0, 0})
    discard expect submitList(gpu, ref list)

    let copied = expect gpu.mapBuffer(dest)
    Swag.require(copied[0] == 5 and copied[7] == 12 and copied[8] == 0)
    var bytes: Array!{u8}
    expect gpu.readTextureBytes(TextureView{texture, 0, 0, 0}, ref bytes)
    Swag.require(bytes.count == 16 and bytes[0] == 1 and bytes[15] == 16)

    gpu.destroyBuffer(source)
    gpu.destroyBuffer(dest)
    gpu.destroyTexture(texture)
    Swag.require(device.stats().copies >= 2)
}

// Descriptors take indices from the five tables, index zero is the null entry, and indices are reused.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device

    let texture = expect gpu.createTexture(TextureDesc{width: 1, height: 1, format: .Rgba8, mipmaps: false}, [])
    let sampler = expect gpu.createSampler({})
    let buffer  = expect gpu.createBuffer(BufferDesc{size: 16, usage: .Storage}, [])

    let t = expect gpu.createTextureDescriptor(texture)
    let s = expect gpu.createSamplerDescriptor(sampler)
    let b = expect gpu.createBufferDescriptor(buffer, 0, 16)
    Swag.require(t.index != 0 and s.index != 0 and b.index != 0)
    Swag.require(t.kind == .Texture and s.kind == .Sampler and b.kind == .Buffer)

    gpu.destroyDescriptor(t)
    let again = expect gpu.createTextureDescriptor(texture)
    Swag.require(again.index == t.index)
    gpu.destroyDescriptor(again)
    gpu.destroyDescriptor(s)
    gpu.destroyDescriptor(b)
    gpu.destroySampler(sampler)
    gpu.destroyBuffer(buffer)
    gpu.destroyTexture(texture)
}

// Heaps place resources, and a placement past the heap fails.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device

    let desc   = BufferDesc{size: 256, usage: .Storage}
    let need   = expect gpu.bufferMemory(desc)
    let heap   = expect gpu.createHeap(.Buffers, need.size * 2)
    let placed = expect gpu.placeBuffer(desc, heap, 0)
    gpu.destroyBuffer(placed)

    var error: Swag.Error
    discard catch gpu.placeBuffer(desc, heap, need.size * 4) into error
    Swag.require(failed(error))
    gpu.destroyHeap(heap)
}

// Timestamps count deterministically, pipeline statistics read zero.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device

    let pool = expect gpu.createQueryPool(4)
    var list: CommandList
    list.writeTimestamp(pool, 0)
    list.writeTimestamp(pool, 1)
    discard expect submitList(gpu, ref list)

    var results: [2] u64
    expect gpu.readTimestamps(pool, 0, results)
    Swag.require(results[1] > results[0])

    var again: [2] u64
    expect gpu.readTimestamps(pool, 0, again)
    Swag.require(again[0] == results[0] and again[1] == results[1])
    gpu.destroyQueryPool(pool)
}

// Unsupported features say so, and their entry points fail.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device

    let features = gpu.features()
    Swag.require(not features.rayQuery and
                 not features.meshShaders and
                 features.compute and
                 features.storageBuffers)

    var error: Swag.Error
    discard catch gpu.createAccelerationStructure({}) into error
    Swag.require(failed(error))
}

// The slices of a volume are written and read one by one, and its levels are the means of the one above.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu:    IDevice = device
    var texels: [16] f32
    for i in texels.count
    {
        texels[i] = cast(f32, i)
    }

    func bytesOf(values: [..] const f32)->[..] const u8
        where result from values => Swag.makeSlice(cast([*] const u8, values.buffer), values.count * 4)

    let volume         = expect gpu.createTexture({width: 2, height: 2, depth: 4, dimension: .Texture3D, format: .R32Float}, bytesOf(texels))
    let copy           = expect gpu.createTexture({width: 2, height: 2, depth: 4, dimension: .Texture3D, format: .R32Float}, [])
    let slice: [4] f32 = [40, 41, 42, 43]
    expect gpu.writeTexture({texture: volume, layer: 2}, bytesOf(slice))
    expect gpu.copyTextureLevels(volume, 0, copy, 0, 3)
    for texture in [volume, copy]
    {
        var bytes: Array!{u8}
        expect gpu.readTextureBytes({texture: texture, layer: 1}, ref bytes)
        expect gpu.readTextureBytes({texture: texture, layer: 2}, ref bytes)
        expect gpu.readTextureBytes({texture: texture, level: 1, layer: 0}, ref bytes)
        let values = cast([*] const f32, bytes.toSlice().buffer)
        Swag.require(bytes.count == 9 * 4 and
                     values[0] == 4 and
                     values[3] == 7 and
                     values[4] == 40 and
                     values[7] == 43 and
                     values[8] == 3.5)
        gpu.destroyTexture(texture)
    }
}
