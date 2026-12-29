#global private
#global #[Swag.StrictSafety]

using Core, Core.Math.Simd

struct BufferPush
{
    output: Canvas.Elements!{u32}
    count, base: u32
}

#[Swag.Shader.Compute(8)]
func fillOutput(push: BufferPush)
{
    let at = Swag.Shader.globalInvocationId().x
    if at < push.count
    {
        push.output[at] = push.base + 3 * at
    }
}

struct ImagePush
{
    input:  Canvas.ConstElements!{u32}
    output: Canvas.Texels!{.Rgba16F}
    width, height, count: u32
}

#[Swag.Shader.Compute(8, 2)]
func writeImage(push: ImagePush)
{
    let at = Swag.Shader.globalInvocationId()
    if at.x < push.width and at.y < push.height
    {
        let index = (at.y * push.width + at.x) % push.count
        push.output.store([cast(s32, at.x), cast(s32, at.y)], [cast(f32, push.input[index]), cast(f32, at.x), cast(f32, at.y), 1])
    }
}

struct StorageImagePush
{
    target: u32
}

#[Swag.Shader.Compute]
func writeArrayImage(push: StorageImagePush)
{
    let image = Swag.Shader.image2DArray(0, 3, push.target, .Rgba16F)
    Swag.Shader.store(image, [0, 0, 1], [1, 0, 0, 1])
}

#[Swag.Shader.Compute]
func writeVolumeImage(push: StorageImagePush)
{
    let image = Swag.Shader.image3D(0, 3, push.target, .Rgba16F)
    Swag.Shader.store(image, [0, 0, 0], [1, 0, 0, 1])
}

struct StorageReadPush
{
    source: u32
    output: Canvas.Texels!{.Rgba16F}
}

#[Swag.Shader.Compute]
func readArrayImage(push: StorageReadPush)
{
    let image = Swag.Shader.image2DArray(0, 3, push.source, .Rgba16F)
    push.output.store([0, 0], Swag.Shader.load(image, [0, 0, 0]))
}

func verifyExplicitExternalImage(device: IDevice, target: TargetHandle) fail
{
    let texture = try device.createTexture({width: 2, height: 2, format: .Rgba16Float,
                                            dimension: .Array2D, layers: 2, storage: true}, [])
    defer device.destroyTexture(texture)
    let storage = try device.createStorageTextureDescriptor(texture, 0)
    defer device.destroyDescriptor(storage)

    var canvas: Canvas.Context
    try canvas.open(device)
    defer canvas.close()
    try canvas.begin(target, {})
    requireError(try canvas.dispatch(writeArrayImage, StorageImagePush{storage.index}), Errors.BadParameterError)
    Swag.require(canvas.commands.isEmpty())
    try canvas.dispatch(writeArrayImage, StorageImagePush{storage.index}, 1, 1, 1)
    var entry, exit: CommandList
    entry.barrier(Barrier.ofTexture(texture, .ShaderRead, .ShaderWrite))
    exit.barrier(Barrier.ofTexture(texture, .ShaderWrite, .ShaderRead))
    let work = canvas.finish()
    try device.wait(try device.submit({lists: [ref entry, work, ref exit]}))
    let pixels = try device.readTextureTexels({texture, layer: 1})
    let pixel = Gpu.readTexel(pixels.format, unwrap pixels.bytes.buffer, 0)
    Swag.require(pixel[0] == 1 and pixel[1] == 0 and pixel[2] == 0 and pixel[3] == 1)
}

internal func verifyCanvasComputeExtent(device: IDevice) fail
{
    var canvas: Canvas.Context
    try canvas.open(device)
    defer canvas.close()
    let target = try device.createTarget({width: 1, height: 1, format: .Rgba8})
    defer device.destroyTarget(target)
    let values = try canvas.createBuffer!{u32}(13)
    let unused = try canvas.createBuffer!{u32}(17)
    let image = try canvas.createImage!{.Rgba16F}(9, 3)

    try canvas.begin(target, {})
    try canvas.dispatch(fillOutput, BufferPush{values.elements, 13, 100})
    try canvas.dispatch(fillOutput, BufferPush{values.elements, 8, 20}, 8)
    let commandCount = canvas.commands.commands.count
    let barrierCount = canvas.commands.barrierData.count
    let index = image.texels.index
    requireError(try canvas.dispatch(writeArrayImage, StorageImagePush{index}), Errors.BadParameterError)
    requireError(try canvas.dispatch(writeVolumeImage, StorageImagePush{index}), Errors.BadParameterError)
    requireError(try canvas.dispatch(writeArrayImage, StorageImagePush{index}, 1, 1, 1), Errors.BadParameterError)
    requireError(try canvas.dispatch(writeVolumeImage, StorageImagePush{index}, 1, 1, 1), Errors.BadParameterError)
    requireError(try canvas.dispatch(readArrayImage, StorageReadPush{index, image.texels}), Errors.BadParameterError)
    requireError(try canvas.dispatch(readArrayImage, StorageReadPush{index, image.texels}, 1, 1, 1), Errors.BadParameterError)
    Swag.require(canvas.commands.commands.count == commandCount and canvas.commands.barrierData.count == barrierCount)
    try canvas.dispatch(writeImage, ImagePush{values.constElements, image.texels, 9, 3, 13})
    let list = canvas.finish()
    let expectedGroups: [3] [3] u32 = [[2, 1, 1], [1, 1, 1], [2, 2, 1]]
    var runs: u32
    for command in list.commands
    {
        if command.kind == .Dispatch
        {
            Swag.require(runs < expectedGroups.count and Slice.equals(command.groups, expectedGroups[runs]))
            runs += 1
        }
        else if command.kind == .Barrier
        {
            for barrier in list.barriersOf(command) where barrier.resource == .Buffer
            {
                Swag.require(barrier.buffer != unused.buffer)
            }
        }
        Swag.require(command.kind != .CopyBuffer and command.kind != .CopyBufferToTexture)
    }
    Swag.require(runs == expectedGroups.count and canvas.pipelines.count == 2)

    let size = values.count * #sizeof(u32)
    let readback = try device.createBuffer({size: size, usage: .CopyDest, memory: .Readback}, [])
    defer device.destroyBuffer(readback)
    var copy: CommandList
    copy.barrier(Barrier.ofBuffer(values.buffer, .AnyRead, .CopySource))
    copy.copyBuffer(values.buffer, 0, readback, 0, size)
    copy.barrier(Barrier.ofBuffer(values.buffer, .CopySource, .AnyRead))
    try device.wait(try device.submit({lists: [list, ref copy]}))
    try device.invalidateBuffer(readback, 0, size)
    let bytes = try device.mapBuffer(readback)
    for at in values.count
    {
        let expected = (at < 8 ? 20_u32 : 100_u32) + 3 * cast(u32, at)
        Swag.require(Slice.loadAt!{u32}(bytes, at * #sizeof(u32)) == expected)
    }

    let texels = try device.readTextureTexels({texture: image.texture})
    Swag.require(texels.width == 9 and texels.height == 3 and texels.format == .Rgba16Float)
    for y in 3_u32
    {
        for x in 9_u32
        {
            let at = y * 9 + x
            let index = at % 13
            let expected = (index < 8 ? 20_u32 : 100_u32) + 3 * index
            let value = Gpu.readTexel(texels.format, unwrap texels.bytes.buffer, at)
            Swag.require(value[0] == expected and value[1] == x and value[2] == y and value[3] == 1)
        }
    }
    try verifyExplicitExternalImage(device, target)
}

#test
{
    let device = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(device)
    expect verifyCanvasComputeExtent(device)
}

struct TwoOutputs
{
    left, right: Canvas.Elements!{u32}
}

#[Swag.Shader.Compute]
func writeBoth(push: TwoOutputs)
{
    push.left[0] = 1
    push.right[0] = 2
}

#[Swag.Shader.Compute(8)]
func writeRightOnly(push: TwoOutputs)
{
    let at = Swag.Shader.globalInvocationId().x
    if at < 13
    {
        push.right[at] = 73 + at
    }
}

#[Swag.Shader.Compute]
func atomicOutput(push: BufferPush)
{
    discard Swag.Shader.atomicAdd(ref push.output[0], 1)
}

#[Swag.Shader.Compute]
func noOutput(push: BufferPush)
{
    discard push.count
}

struct VectorOutput
{
    value: Canvas.Elements!{U32x2}
}

#[Swag.Shader.Compute]
func writeVector(push: VectorOutput)
{
    push.value[0] = [1, 2]
}

struct ByteImageOutput
{
    image: Canvas.Texels!{.Rgba8}
}

#[Swag.Shader.Compute]
func writeByteImage(push: ByteImageOutput)
{
    push.image.store([0, 0], [1, 0, 0, 1])
}

#test
{
    let software = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(software)
    let device: IDevice = software
    let original = Swag.Shader.of!{BufferPush, .Compute}(fillOutput)
    var unknown = deref original
    unknown.hasResourceInfo = false

    var canvas, other: Canvas.Context
    expect canvas.open(device)
    defer canvas.close()
    expect other.open(device)
    defer other.close()
    let target = expect device.createTarget({width: 1, height: 1, format: .Rgba8})
    defer device.destroyTarget(target)
    let first = expect canvas.createBuffer!{u32}(128)
    let second = expect canvas.createBuffer!{u32}(13)
    let foreign = expect other.createBuffer!{u32}(13)
    let slice = expect device.createBufferDescriptor(first.buffer, 256, 16)
    defer device.destroyDescriptor(slice)
    let subview = expect Canvas.Elements!{u32}.fromDescriptor(slice)
    let vector = expect Canvas.Elements!{U32x2}.fromDescriptor(first.entry)
    let image = expect canvas.createImage!{.Rgba16F}(9, 3)
    let wrongImage = Canvas.Texels!{.Rgba8}{image.texels.index}
    var removed = expect canvas.createBuffer!{u32}(13)
    let stale = removed.elements
    canvas.destroyBuffer(ref removed)

    expect canvas.begin(target, {})
    let before = canvas.commands.commands.count
    requireError(try canvas.dispatch(writeBoth, TwoOutputs{first.elements, second.elements}), Errors.BadParameterError)
    requireError(try canvas.dispatch(writeBoth, TwoOutputs{first.elements, first.elements}), Errors.BadParameterError)
    requireError(try canvas.dispatch(noOutput, BufferPush{first.elements, 13, 1}), Errors.BadParameterError)
    requireError(try canvas.dispatch(atomicOutput, BufferPush{first.elements, 13, 1}), Errors.BadParameterError)
    requireError(try canvas.dispatch(fillOutput, BufferPush{foreign.elements, 13, 1}), Errors.BadParameterError)
    requireError(try canvas.dispatch(fillOutput, BufferPush{subview, 4, 1}), Errors.BadParameterError)
    requireError(try canvas.dispatch(fillOutput, BufferPush{stale, 13, 1}), Errors.BadParameterError)
    requireError(try canvas.dispatch(writeVector, VectorOutput{vector}), Errors.BadParameterError)
    requireError(try canvas.dispatch(writeByteImage, ByteImageOutput{wrongImage}), Errors.BadParameterError)
    expect canvas.replaceShaders([Canvas.ShaderReplacement{original, ref unknown}])
    requireError(try canvas.dispatch(fillOutput, BufferPush{first.elements, 13, 1}), Errors.BadParameterError)
    Swag.require(canvas.commands.commands.count == before and canvas.pipelines.count == 0)
    expect canvas.dispatch(fillOutput, BufferPush{first.elements, 13, 1}, 13)
    expect device.wait(expect device.submit({lists: [canvas.finish()]}))

    expect canvas.replaceShaders([Canvas.ShaderReplacement{Swag.Shader.of(writeBoth), Swag.Shader.of(writeRightOnly)}])
    expect canvas.begin(target, {})
    expect canvas.dispatch(writeBoth, TwoOutputs{first.elements, second.elements})
    let replacement = canvas.finish()
    var dispatches: u32
    for cmd in replacement.commands where cmd.kind == .Dispatch
    {
        Swag.require(cmd.groups[0] == 2 and cmd.groups[1] == 1 and cmd.groups[2] == 1)
        dispatches += 1
    }
    Swag.require(dispatches == 1)
    expect device.wait(expect device.submit({lists: [replacement]}))
    let bytes = expect software.bufferBytes(second.buffer)
    for at in second.count
    {
        Swag.require(Slice.loadAt!{u32}(bytes, at * #sizeof(u32)) == 73 + at)
    }
}


#test
{
    let software = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(software)
    let foreign = expect CpuDevice.open({checkShaders: true})
    defer CpuDevice.close(foreign)
    let device: IDevice = software
    var canvas, other: Canvas.Context
    expect canvas.open(device)
    defer canvas.close()
    expect other.open(foreign)
    defer other.close()
    let target = expect device.createTarget({width: 1, height: 1, format: .Rgba8})
    defer device.destroyTarget(target)
    var released = expect canvas.createBuffer!{u32}(2)
    let alien = expect other.createBuffer!{u32}(7)
    let old = released.elements
    let retiredEntry = released.entry
    Swag.require(retiredEntry.index == alien.entry.index and retiredEntry != alien.entry)

    canvas.destroyBuffer(ref released)
    expect canvas.begin(target, {})
    requireError(try canvas.dispatch(fillOutput, BufferPush{old, 13, 30}), Errors.BadParameterError)
    requireError(try canvas.dispatch(fillOutput, BufferPush{alien.elements, 13, 90}), Errors.BadParameterError)
    Swag.require(canvas.commands.isEmpty())

    // The shader value only carries the index. Both old and alien resolve to the new allocation.
    let current = expect canvas.createBuffer!{u32}(13)
    Swag.require(current.entry.index == retiredEntry.index and current.entry != retiredEntry)
    expect canvas.dispatch(fillOutput, BufferPush{old, 13, 30})
    expect canvas.dispatch(fillOutput, BufferPush{alien.elements, 13, 90})
    let list = canvas.finish()
    var dispatches: u32
    for cmd in list.commands where cmd.kind == .Dispatch
    {
        Swag.require(cmd.groups[0] == 2)
        dispatches += 1
    }
    Swag.require(dispatches == 2)
    expect device.wait(expect device.submit({lists: [list]}))
    let bytes = expect software.bufferBytes(current.buffer)
    for at in current.count
    {
        Swag.require(Slice.loadAt!{u32}(bytes, at * #sizeof(u32)) == 90 + 3 * at)
    }
}
